import 'dart:io' show Directory, Platform;

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:material_ui/material_ui.dart';

import 'app.dart';
import 'core/app_presence.dart';
import 'core/backend_launcher.dart';
import 'core/inbound_auth_api.dart';
import 'core/message_extent_cache.dart';
import 'core/portable_paths.dart';
import 'core/settings_store.dart';
import 'core/system_accent.dart';
import 'core/system_notifications.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  // 前台 / 后台的唯一判据：界面正被看着时不发系统通知（见 core/system_notifications.dart）。
  AppPresence.install();
  // Windows 的系统通知在发第一条之前要先登记 toast 的 AUMID
  // （`local_notifier.setup`，见 core/system_notifications.dart 的 init）。
  // 失败只留日志：通知是顺带提醒，不能拦住启动。
  await SystemNotifications.init();
  // media_kit 已移除：Windows 视频改用系统播放器（见 widgets/windows_video_card.dart），
  // 手机端走官方 video_player。media_kit 已移除，不再需要初始化。
  // 必须在第一次碰 SharedPreferences 之前装（见 portable_paths.dart 文件头）：
  // 受限会话里 ComfyHub.exe 写不了 %APPDATA%，偏好保存一直报 errno 5；
  // 默认位置写得进的正常机器上这一步是空操作。
  await installPortablePaths();
  // 消息高度缓存要在首帧之前读进来，滚动条才能从第一帧起就命中上次量过的高度。
  // 读失败 / 文件不存在只是按空缓存继续（见 core/message_extent_cache.dart），
  // 绝不能拦住启动。
  //
  // Windows 落在运行根目录的 app-support（与偏好的“内容一律存在自身文件夹内”一致，
  // 也避免受限会话写 %APPDATA%）；手机走应用自己的支持目录。
  final root = Platform.isWindows ? BackendLauncher.detectProjectRoot() : null;
  await AiMessageExtentCache.instance.init(
    root: root == null
        ? null
        : Directory('$root${Platform.pathSeparator}app-support'),
  );
  final settings = SettingsStore();
  await settings.load();
  // **配对令牌要在第一帧之前读进内存**（2026-11-09 真机）。
  //
  // 以前它只在 `AiWorkspaceStore._doLoad()` 里读，而画廊 / 提示词 / NSFW 开关的数据
  // 在启动闸门放开后**同时**开跑 —— 那些请求读的是 `PairingTokenCache`，此刻还是空，
  // 一进入 App 就出现一条 `需要配对令牌（X-ComfyHub-Token）`，需手动刷新才恢复。
  // 手机连的是电脑的后端，闸门开着时没有这个头一律 403，所以"谁先跑"必须由这里定。
  //
  // 桌面（以及 Web）没有密钥库：跳过，`PairingTokenCache` 保持 null（既有语义不变）。
  if (!kIsWeb && Platform.isAndroid) {
    try {
      await PairingTokenStore().read();
    } catch (_) {
      // 桥未启动 / 密钥库不可读：按"未配对"处理，页面会如实说明，在设置中重新配置即可 ——
      // 这一步绝不许拦住启动。
    }
  }
  // 平台强调色在**首帧之前**读一次：主题一画就要用，晚一步会先闪默认紫。
  // 取不到（Linux / macOS / 老 Android）就是 null，回默认配色 —— 不阻塞、不报错。
  await SystemAccent.detect();
  // 本地服务（后端）由 BackendLauncher 在首屏自动拉起：它直接执行
  // `<运行根>\backend\comfyhub-server-rs.exe`（见 lib\core\backend_paths.dart），
  // 无需预先手动操作，也不依赖 PowerShell。
  final launcher = BackendLauncher(settings);
  // 导航状态（选中哪一页）挂在**整棵树的最外层**：桌面端打开详情窗口时，多窗口宿主
  // 底下的界面会被整个重建（`ViewAnchor` 的固有行为），状态放在界面里就会丢
  // —— 现象是"第一次点开详情，主界面跳回 AI 工作台"（见 `ShellNavState`）。
  runApp(
    NavStateHolder(
      child: ComfyHubApp(settings: settings, launcher: launcher),
    ),
  );
}
