import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart'
    show debugPrint, kIsWeb, visibleForTesting;
import 'package:flutter/services.dart';
import 'package:local_notifier/local_notifier.dart';

import 'app_presence.dart';

/// 系统通知（桌面与手机各接各的）。
///
/// # 为什么 Windows 用 `local_notifier`
///
/// 这里要的是"发一条、点开回到 App"。试过两条走不通的路：
///   ① 自己调 `Shell_NotifyIcon` 发气泡：气泡被点开时系统只把
///      `NIN_BALLOONUSERCLICK` 发回进程，**不把切前台的权限一起交过来** ——
///      那一刻前台还是 Shell 的通知宿主窗口，`SetForegroundWindow` 一律被拒；
///   ② `flutter_local_notifications`：它按 CLSID 走 COM 激活，但免安装（非 MSIX）
///      的应用没有 `CLSID\{…}\LocalServer32` 注册项，点通知会另起一个
///      `ComfyHub.exe -Embedding`（第二实例），运行中的窗口收不到任何回调
///      （2026-11-19 实测：系统确实起了新进程，主窗口没任何变化）。
///
/// `local_notifier`（WinToast）订阅的是 toast 对象自己的 `Activated` 事件，点击
/// 在本进程里就能收到（2026-11-18 实测回调会进来）。所以：
///   发通知 → `LocalNotification.onClick` → [\_bringMainWindowToFront] →
///   `comfyhub/window` 通道（runner 侧 `ShowWindow` + `SetForegroundWindow`）。
///
/// 通道名 `comfyhub/notifications` 只剩 Android 在用（`ReplyNotificationBridge.kt`）。
///
/// 失败**不抛给调用方**：通知是"顺带提醒"，发不出去不能让聊天流程报错；
/// 但会留一条 `debugPrint`，排查时看得到"为什么没弹"。
///
/// 触发条件是**软件不在前台**（见 [AppPresence]）：窗口正被看着时回复就在界面上，
/// 再弹一条系统通知属于重复提醒。
class SystemNotifications {
  SystemNotifications._();

  /// Android 侧的方法通道（`ReplyNotificationBridge.kt`）。
  static const MethodChannel _channel = MethodChannel('comfyhub/notifications');

  /// Windows 侧"把主窗口叫回前台"的通道（`windows/runner/window_channel.cpp`）。
  /// 主窗口句柄只有 runner 知道：`window_manager` 那一类按"活动窗口"取句柄的方案，
  /// 在软件处于后台（= 发通知的前提）时拿不到任何窗口。
  static const MethodChannel _windowChannel = MethodChannel('comfyhub/window');

  /// 通知归属的应用名（`local_notifier.setup` 用它建开始菜单快捷方式 / AUMID）。
  static const String _appName = 'ComfyHub';

  /// 这台设备有没有接系统通知。
  static bool get supported {
    if (kIsWeb) return false;
    return Platform.isAndroid || Platform.isWindows;
  }

  /// 用例用：替换真实的系统出口（Android 的方法通道 / Windows 的 toast），
  /// 让"发不发"的判据可以脱离原生插件测。
  @visibleForTesting
  static Future<bool> Function(String title, String body, bool failed)?
  debugSender;

  /// 用例用：替换"待确认通知"的出口。
  ///
  /// 与 [debugSender] 分开：两类通知的判据（偏好开关 / 前台与否）各自都能断言，
  /// 而且不会因为"回复通知没发"掩盖"待确认通知发了"。
  @visibleForTesting
  static Future<bool> Function(String title, String body)? debugApprovalSender;

  /// 桌面端在 `main()` 里初始化一次（手机端没有这一步）。
  ///
  /// `local_notifier` 要先用 `setup` 登记 toast 的 AUMID / 开始菜单快捷方式，
  /// 之后 `show` 才发得出去。任何失败都只留日志：通知是 best-effort，不能拦住启动。
  static Future<void> init() async {
    if (kIsWeb || !Platform.isWindows) return;
    try {
      await localNotifier.setup(appName: _appName);
    } catch (e) {
      debugPrint('[notifications] 初始化系统通知失败：$e');
    }
  }

  /// 申请系统通知权限（Android 13+ 的运行时权限；Windows 恒为已授权）。
  ///
  /// 返回 **当前**是否已授权，不等于用户会在弹窗里点允许 —— 调用方不要拿它当
  /// "用户拒绝了"的证据，只能说"这一刻还没授权"。
  static Future<bool> requestPermission() async {
    if (!supported) return false;
    // Windows 的 toast 没有运行时权限：能否显示由系统设置决定。
    if (Platform.isWindows) return true;
    try {
      return await _channel.invokeMethod<bool>('requestPermission') ?? false;
    } on MissingPluginException {
      // 通道没挂上（测试进程 / 还没重新构建原生侧）：当作没有系统通知。
      return false;
    } on PlatformException catch (e) {
      debugPrint('[notifications] 申请通知权限失败：$e');
      return false;
    } catch (e) {
      // 通道另一侧的意外错误同样不能影响聊天（通知是 best-effort）。
      debugPrint('[notifications] 申请通知权限时出错：$e');
      return false;
    }
  }

  /// 发一条"AI 回复结束"的通知。
  ///
  /// [title] 用**触发的对话标题**，[body] 是摘要；[failed] 只影响文案 / 语气。
  /// 返回是否真的交给了系统。
  ///
  /// **窗口在前台时直接不发**（见 [AppPresence]）：回复已经出现在对话里，再弹一条
  /// 系统通知属于重复提醒。判据放在这里而不是调用方，新增调用点不会绕过它。
  static Future<bool> showReply({
    required String title,
    required String body,
    required bool failed,
  }) async {
    if (!supported) return false;
    if (AppPresence.isForeground) {
      // 不是失败：窗口正被看着，回复已经在对话里。留一行日志，排查"为什么没弹"时有据可查。
      debugPrint('[notifications] 软件在前台，不弹这条通知');
      return false;
    }
    final sender = debugSender;
    if (sender != null) return sender(title, body, failed);
    if (Platform.isWindows) return _showWindowsToast(title, body);
    return _showAndroidNotification(title, body, failed);
  }

  /// 发一条"有一条操作在等你确认"的通知。
  ///
  /// [title] / [body] 由 Store 按待批清单组装（见 `AiApprovalNotice`）；这里只负责
  /// "发不发、发到哪"。返回是否真的交给了系统。
  ///
  /// **与 [showReply] 同一条前台判据**（见 [AppPresence]）：窗口正被看着时审批卡就在
  /// 界面上，再弹一条系统通知属于重复提醒。判据放在这里而不是调用方 ——
  /// 新增调用点不会绕过它。
  static Future<bool> showApproval({
    required String title,
    required String body,
  }) async {
    if (!supported) return false;
    if (AppPresence.isForeground) {
      debugPrint('[notifications] 软件在前台，不弹这条通知');
      return false;
    }
    final sender = debugApprovalSender;
    if (sender != null) return sender(title, body);
    if (Platform.isWindows) return _showWindowsToast(title, body);
    // 手机上审批归桌面（待批清单那边本来就不轮询），这一路只在系统里留一条通知；
    // `failed: false` 只影响图标与优先级的观感，"等你确认"不是失败。
    return _showAndroidNotification(title, body, false);
  }

  /// Windows：发一条系统 toast；点开时把主窗口叫回前台。
  static Future<bool> _showWindowsToast(String title, String body) async {
    final notification = LocalNotification(title: title, body: body);
    notification.onClick = () {
      debugPrint('[notifications] 点了通知，把主窗口叫回前台');
      unawaited(_bringMainWindowToFront());
    };
    try {
      await notification.show();
      return true;
    } on MissingPluginException {
      return false;
    } catch (e) {
      debugPrint('[notifications] 发通知失败：$e');
      return false;
    }
  }

  /// 把主窗口还原 / 显示 / 切到前台（见 `windows/runner/window_channel.cpp`）。
  ///
  /// 通知被点开时调用：系统已经把前台权限交给本进程（toast 激活），
  /// 这时 `SetForegroundWindow` 才有效。
  static Future<void> _bringMainWindowToFront() async {
    try {
      final foreground = await _windowChannel.invokeMethod<bool>(
        'bringToFront',
      );
      debugPrint('[notifications] 主窗口回到前台：$foreground');
    } on MissingPluginException {
      // 原生侧还没重建：通知本身已经发出来了，这里只能如实留一行日志。
      debugPrint('[notifications] 没有 bringToFront 通道，窗口不会自己到前面来');
    } catch (e) {
      debugPrint('[notifications] 把窗口叫回前台失败：$e');
    }
  }

  /// Android：交给 `ReplyNotificationBridge.kt` 发一条 `NotificationManager` 通知。
  static Future<bool> _showAndroidNotification(
    String title,
    String body,
    bool failed,
  ) async {
    try {
      return await _channel.invokeMethod<bool>('showReply', {
            'title': title,
            'body': body,
            'failed': failed,
          }) ??
          false;
    } on MissingPluginException {
      return false;
    } on PlatformException catch (e) {
      debugPrint('[notifications] 发通知失败：$e');
      return false;
    } catch (e) {
      debugPrint('[notifications] 发通知时出错：$e');
      return false;
    }
  }
}
