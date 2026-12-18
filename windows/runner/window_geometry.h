#ifndef RUNNER_WINDOW_GEOMETRY_H_
#define RUNNER_WINDOW_GEOMETRY_H_

#include <windows.h>

#include <string>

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
// 工作区；offset_x / offset_y 为逻辑像素的错位量（同类型窗口同时开多扇时
// 依次错开，避免完全叠在一起）。
bool RestoreOrPlaceWindow(HWND hwnd, HWND anchor, const std::string& key,
                          int offset_x, int offset_y);

// 记住某个窗口当前的外框并立即写入文件。失败只影响"下次恢复"，不拦当前动作。
bool RememberWindowBounds(HWND hwnd, const std::string& key);

#endif  // RUNNER_WINDOW_GEOMETRY_H_
