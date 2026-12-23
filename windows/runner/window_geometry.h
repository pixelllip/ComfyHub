#ifndef RUNNER_WINDOW_GEOMETRY_H_
#define RUNNER_WINDOW_GEOMETRY_H_

#include <windows.h>

#include <string>
#include <vector>

// 独立窗口的位置与大小（窗口外框，物理像素）。
struct WindowBounds {
  int x = 0;
  int y = 0;
  int width = 0;
  int height = 0;
};

// 读取并准备 `<工作区根>\app-support\window-geometry.txt`。
// 文件不存在或读不出来时从空表开始，不拦启动；之后仍可正常记住本次会话的位置。
void InitializeWindowGeometry(const std::wstring& workspace_root);

// 取某一类窗口上次记住的普通状态外框（不保存最大化 / 最小化时的状态）。
bool GetSavedWindowBounds(const std::string& key, WindowBounds* bounds);

// 主窗口启动后按上次记住的外框还原（没有记录或记录不可用时返回 false）。
bool ApplySavedWindowBounds(HWND hwnd, const std::string& key);

// 新开的详情窗口：有同类型记录就还原，没有就居中到主窗口所在显示器的
// 工作区；同类型的 [avoid] 窗口已经占着候选位置时按 offset_x / offset_y
// （逻辑像素）一档一档往右下让开，直到不与它们同位。同一类型不管开几扇都
// 共用 key 那一份记忆。成功时把最终外框写进 placed（调用方保存时用来识别
// "用户有没有动过这扇窗"）。
bool RestoreOrPlaceWindow(HWND hwnd, HWND anchor, const std::string& key,
                          int offset_x, int offset_y,
                          const std::vector<HWND>& avoid,
                          WindowBounds* placed);

// 记住某个窗口当前的外框并立即写入文件。失败只影响"下次恢复"，不拦当前动作。
//
// 给了 placed（开窗时由 RestoreOrPlaceWindow 摆出来的外框）且当前外框与它
// 一模一样时，说明用户没有动过这扇窗（只是同类型错位出来的位置），此时只把
// 当前外框写进 current、不写回共享记忆，避免记忆随每次错开越漂越远。
// 成功（写入或无需写入）返回 true，并把窗口此刻的外框写进 current。
bool RememberWindowBounds(HWND hwnd, const std::string& key,
                          const WindowBounds* placed, WindowBounds* current);

#endif  // RUNNER_WINDOW_GEOMETRY_H_
