#ifndef RUNNER_WINDOW_CHANNEL_H_
#define RUNNER_WINDOW_CHANNEL_H_

#include <flutter/binary_messenger.h>
#include <windows.h>

// 注册 `comfyhub/window` 方法通道：把窗口叫回前台，并操作独立窗口的位置。//
// # 为什么需要它
//
// 系统通知（Windows 上是 toast，见 `lib/core/system_notifications.dart`）被点开时，
// 应用拿到的是"通知被激活"，窗口本身不会自己到前面来；一个后台进程直接
// `SetForegroundWindow` 会被前台锁拒绝（窗口只在任务栏闪一下）。toast 的激活
// 会给本进程移交前台权限，但**必须由窗口自己这一侧**去显示 / 还原 / 切前台 ——
// 所以这里把窗口句柄留在原生侧，用一条方法通道暴露 `bringToFront`。
//
// 为什么不用 `window_manager`：它按 `GetActiveWindow()` 找"当前窗口"，而软件在后台时
// 本线程根本没有活动窗口（这正是发通知的前提），拿到的永远是 null；主窗口句柄只有
// runner 自己知道。
//
// 方法：
//   * `bringToFront` → 还原（最小化时）/ 显示 / 切前台；返回**此刻**是否已在前台。
//     不传 `handle` = 主窗口，没成功会挂一个 100ms 的定时器重试约 2 秒（Shell 的
//     通知宿主窗口收起需要一点时间）；传 `handle` = 同进程的独立详情窗，保留其
//     普通 / 最小化 / 最大化状态并直接切到前台。
//   * `restoreWindow`（key / handle / stepX / stepY / avoid）→ 有记住的外框就还原
//     到工作区内，没有就居中到主窗口所在显示器；avoid 是当前还开着的同类型窗口，
//     候选位置被它们占着时按 step（逻辑像素）往右下让开一档。返回实际摆好的
//     `{x, y, width, height}`（物理像素）。
//   * `saveWindow`（key / handle / placed?）→ 记住该窗口当前普通状态的外框，返回
//     窗口此刻的 `{x, y, width, height}`。当前外框与 placed（开窗时摆出来的）
//     完全一样说明用户没动过它，不写回共享记忆（避免每次错位都把记忆带偏）。
//
// 位置记忆按"窗口类型"记（key 为 media / prompt / blueprint 等），不是按每个
// 产物记；数据落在 `<工作区根>\app-support\window-geometry.txt`，不占用设置项。
// 传入的窗口句柄必须属于本进程，否则一律当作无效（返回 false）。
//
// 切前台的三步（由轻到重，见 `BringMainWindowToFront`）：
//   ① 还原 / 显示 + `SetForegroundWindow`（有前台权限时这一步就够）；
//   ② 前台是 Shell 的通知界面（通知中心浮层）→ 发 Esc 收掉再切（它不收起来就会盖住我们）；
//   ③ 仍被前台锁拒绝 → 置顶后在自己的**标题栏**上注入一次真实点击，借"用户点击"激活
//     （后台进程只有收到输入才被允许切前台；这条点击打在非客户区，不会触发任何界面动作）。
void RegisterWindowChannel(flutter::BinaryMessenger* messenger, HWND window);

// 窗口消息分发：命中重试定时器时返回 true（调用方返回 0）。
bool HandleWindowMessage(HWND hwnd, UINT message, WPARAM wparam, LPARAM lparam);

// 把主窗口还原 / 显示 / 切到前台（最小化时先还原；Shell 的通知中心浮层还开着时先收掉）。
// 供 `toast_activation.cpp` 在通知被激活时调用。
void BringMainWindowToFront();

#endif  // RUNNER_WINDOW_CHANNEL_H_
