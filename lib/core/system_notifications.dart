import 'dart:io' show Platform;

import 'package:flutter/foundation.dart' show debugPrint, kIsWeb;
import 'package:flutter/services.dart';

import 'app_presence.dart';

/// 系统通知（桌面与手机各接各的）。
///
/// 为什么不用现成的通知插件：这里只需要"发一条、点开回到 App"这一件事，
/// 两端各自已有的系统集成（Android 的 `NotificationManager`、Windows 的
/// 通知区域）已经够用，不值得为此再引一个带调度 / 权限 / 时区的依赖。
///
/// 通道名 `comfyhub/notifications`：
///   * Android → `ReplyNotificationBridge.kt`；
///   * Windows → `notification_channel.cpp`。
/// 其余平台（Web / macOS / Linux）没有实现，[supported] 为 false，调用直接返回 false。
///
/// 失败**不抛给调用方**：通知是"顺带提醒"，发不出去不能让聊天流程报错；
/// 但会留一条 `debugPrint`，排查时看得到"为什么没弹"。
///
/// 触发条件是**软件不在前台**（见 [AppPresence]）：窗口正被看着时回复就在界面上，
/// 再弹一条系统通知属于重复提醒。
class SystemNotifications {
  SystemNotifications._();

  static const MethodChannel _channel = MethodChannel('comfyhub/notifications');

  /// 这台设备有没有接系统通知。
  static bool get supported {
    if (kIsWeb) return false;
    return Platform.isAndroid || Platform.isWindows;
  }

  /// 申请系统通知权限（Android 13+ 的运行时权限；Windows 恒为已授权）。
  ///
  /// 返回 **当前**是否已授权，不等于用户会在弹窗里点允许 —— 调用方不要拿它当
  /// "用户拒绝了"的证据，只能说"这一刻还没授权"。
  static Future<bool> requestPermission() async {
    if (!supported) return false;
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
  /// [title] 用**触发的对话标题**，[body] 是摘要；[failed] 只影响通知的图标 / 语气。
  /// 返回是否真的交给了系统（Windows 通知区域有时会拒收，见原生侧注释）。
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
