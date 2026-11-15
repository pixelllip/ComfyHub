#ifndef RUNNER_NOTIFICATION_CHANNEL_H_
#define RUNNER_NOTIFICATION_CHANNEL_H_

#include <flutter/binary_messenger.h>
#include <windows.h>

// 注册 `comfyhub/notifications` 方法通道（AI 答完 / 失败的系统提醒）。
//
// # 为什么走原生
//
// Flutter 没有"发系统通知"的内置 API；这里只需要"发一条、点开把窗口叫到前面"，
// 两端各自用系统现成的那一套即可，不为此引一个带调度 / 权限 / 时区的插件：
//   * Android → NotificationManager（`ReplyNotificationBridge.kt`）；
//   * Windows → 通知区域的气泡提醒（`Shell_NotifyIcon`）。
//
// Windows 侧刻意**不**用 WinRT 的 Toast：那套要求应用在开始菜单里有带 AUMID 的
// 快捷方式，而这个 App 是免安装目录（`pack-release.ps1` 只产出文件夹），
// 没注册 AUMID 时 `Show()` 会静默失败。`NIF_INFO` 气泡在 Windows 10/11 上同样
// 进通知中心，且对免安装应用一条都不缺。
//
// 方法（全部同步返回 bool）：
//   * `requestPermission` → Windows 没有运行时通知权限，恒 true；
//   * `showReply`         → 参数 `{title, body, failed}`，是否交给了系统。
//
// [window] 是主窗口句柄：气泡挂在它上面（点气泡能把窗口叫到前台），
// 15 秒后由 `HandleNotificationMessage` 里的定时器把托盘图标收掉。
void RegisterNotificationChannel(flutter::BinaryMessenger* messenger,
                                 HWND window);

// 窗口消息分发：命中气泡点击 / 自动收尾定时器时返回 true（调用方返回 0）。
bool HandleNotificationMessage(HWND hwnd, UINT message, WPARAM wparam,
                               LPARAM lparam);

// 关窗时把托盘图标撤掉（不撤会留一个"幽灵"图标到下次登录）。
void RemoveNotificationIcon();

#endif  // RUNNER_NOTIFICATION_CHANNEL_H_
