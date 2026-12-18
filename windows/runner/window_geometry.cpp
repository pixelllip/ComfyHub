#include "window_geometry.h"

#include <flutter_windows.h>

#include <algorithm>
#include <fstream>
#include <map>
#include <sstream>

namespace {

std::wstring g_store_path;
std::map<std::string, WindowBounds> g_saved;

bool BoundsUsable(const WindowBounds& bounds) {
  return bounds.width > 0 && bounds.height > 0 && bounds.width <= 32768 &&
         bounds.height <= 32768 && bounds.x > -100000 && bounds.x < 100000 &&
         bounds.y > -100000 && bounds.y < 100000;
}

RECT BoundsToRect(const WindowBounds& bounds) {
  RECT rect{};
  rect.left = bounds.x;
  rect.top = bounds.y;
  rect.right = bounds.x + bounds.width;
  rect.bottom = bounds.y + bounds.height;
  return rect;
}

bool WorkArea(HMONITOR monitor, RECT* work) {
  MONITORINFO info{};
  info.cbSize = sizeof(info);
  if (::GetMonitorInfoW(monitor, &info) == FALSE) {
    return false;
  }
  *work = info.rcWork;
  return true;
}

/// 取窗口"还原后"的外框而非当前屏幕矩形：最大化 / 最小化时用当前矩形会把
/// 整屏大小或任务栏旁那一小块记下来，下次恢复就会变成错误的尺寸。
bool ReadWindowNormalBounds(HWND hwnd, WindowBounds* bounds) {
  WINDOWPLACEMENT placement{};
  placement.length = sizeof(placement);
  RECT rect{};
  if (::GetWindowPlacement(hwnd, &placement) != FALSE) {
    rect = placement.rcNormalPosition;
  } else if (::GetWindowRect(hwnd, &rect) == FALSE) {
    return false;
  }
  bounds->x = rect.left;
  bounds->y = rect.top;
  bounds->width = rect.right - rect.left;
  bounds->height = rect.bottom - rect.top;
  return BoundsUsable(*bounds);
}

/// 把目标外框夹到显示器工作区内，再设置到窗口上。
///
/// 两个约束缺一不可：保存过位置的显示器被拔掉、分辨率变小、或用户拖到屏幕
/// 边缘时，窗口不能整扇落在可视范围外；同时最小 360 逻辑像素，和主窗口的
/// 最小宽度约定保持一致。
void ApplyClampedBounds(HWND hwnd, WindowBounds desired, HMONITOR monitor) {
  RECT work{};
  if (::IsWindow(hwnd) == FALSE || WorkArea(monitor, &work) == FALSE) {
    return;
  }
  const int dpi = static_cast<int>(FlutterDesktopGetDpiForMonitor(monitor));
  const int min_width = ::MulDiv(360, dpi, 96);
  const int min_height = ::MulDiv(360, dpi, 96);
  const int work_width = static_cast<int>(work.right - work.left);
  const int work_height = static_cast<int>(work.bottom - work.top);

  int width = std::min(std::max(desired.width, min_width), work_width);
  int height = std::min(std::max(desired.height, min_height), work_height);
  width = std::max(width, 1);
  height = std::max(height, 1);

  const int x = std::clamp(desired.x, static_cast<int>(work.left),
                           static_cast<int>(work.right) - width);
  const int y = std::clamp(desired.y, static_cast<int>(work.top),
                           static_cast<int>(work.bottom) - height);
  ::SetWindowPos(hwnd, nullptr, x, y, width, height,
                 SWP_NOZORDER | SWP_NOACTIVATE);
}

bool PersistWindowGeometry() {
  if (g_store_path.empty()) {
    return false;
  }
  const std::wstring temp_path = g_store_path + L".tmp";
  std::ofstream out(temp_path, std::ios::out | std::ios::trunc |
                                    std::ios::binary);
  if (!out.is_open()) {
    return false;
  }
  for (const auto& entry : g_saved) {
    out << entry.first << ' ' << entry.second.x << ' ' << entry.second.y << ' '
        << entry.second.width << ' ' << entry.second.height << '\n';
  }
  out.flush();
  if (!out.good()) {
    out.close();
    ::DeleteFileW(temp_path.c_str());
    return false;
  }
  out.close();
  if (::MoveFileExW(temp_path.c_str(), g_store_path.c_str(),
                    MOVEFILE_REPLACE_EXISTING | MOVEFILE_WRITE_THROUGH) ==
      FALSE) {
    ::DeleteFileW(temp_path.c_str());
    return false;
  }
  return true;
}

}  // namespace

void InitializeWindowGeometry(const std::wstring& workspace_root) {
  g_store_path.clear();
  g_saved.clear();
  if (workspace_root.empty()) {
    return;
  }
  const std::wstring support_dir = workspace_root + L"\\app-support";
  ::CreateDirectoryW(support_dir.c_str(), nullptr);
  g_store_path = support_dir + L"\\window-geometry.txt";

  std::ifstream in(g_store_path, std::ios::in | std::ios::binary);
  if (!in.is_open()) {
    return;
  }
  std::string line;
  while (std::getline(in, line)) {
    std::istringstream fields(line);
    std::string key;
    WindowBounds bounds;
    if (!(fields >> key >> bounds.x >> bounds.y >> bounds.width >>
          bounds.height)) {
      continue;
    }
    if (!key.empty() && BoundsUsable(bounds)) {
      g_saved[key] = bounds;
    }
  }
}

bool GetSavedWindowBounds(const std::string& key, WindowBounds* bounds) {
  if (bounds == nullptr) {
    return false;
  }
  const auto it = g_saved.find(key);
  if (it == g_saved.end() || !BoundsUsable(it->second)) {
    return false;
  }
  *bounds = it->second;
  return true;
}

bool ApplySavedWindowBounds(HWND hwnd, const std::string& key) {
  WindowBounds bounds;
  if (!GetSavedWindowBounds(key, &bounds) || ::IsWindow(hwnd) == FALSE) {
    return false;
  }
  const RECT target = BoundsToRect(bounds);
  const HMONITOR monitor =
      ::MonitorFromRect(&target, MONITOR_DEFAULTTONEAREST);
  ApplyClampedBounds(hwnd, bounds, monitor);
  return true;
}

bool RestoreOrPlaceWindow(HWND hwnd, HWND anchor, const std::string& key,
                          int offset_x, int offset_y) {
  if (::IsWindow(hwnd) == FALSE) {
    return false;
  }

  WindowBounds saved;
  if (GetSavedWindowBounds(key, &saved)) {
    const RECT target = BoundsToRect(saved);
    const HMONITOR monitor =
        ::MonitorFromRect(&target, MONITOR_DEFAULTTONEAREST);
    const int dpi =
        static_cast<int>(FlutterDesktopGetDpiForMonitor(monitor));
    saved.x += ::MulDiv(offset_x, dpi, 96);
    saved.y += ::MulDiv(offset_y, dpi, 96);
    ApplyClampedBounds(hwnd, saved, monitor);
    return true;
  }

  WindowBounds current;
  if (!ReadWindowNormalBounds(hwnd, &current)) {
    return false;
  }
  const HWND anchor_window =
      (anchor != nullptr && ::IsWindow(anchor) != FALSE) ? anchor : hwnd;
  const HMONITOR monitor =
      ::MonitorFromWindow(anchor_window, MONITOR_DEFAULTTONEAREST);
  RECT work{};
  if (WorkArea(monitor, &work) == FALSE) {
    return false;
  }
  const int dpi = static_cast<int>(FlutterDesktopGetDpiForMonitor(monitor));
  WindowBounds desired = current;
  desired.x = static_cast<int>(work.left) +
              (static_cast<int>(work.right - work.left) - current.width) / 2 +
              ::MulDiv(offset_x, dpi, 96);
  desired.y = static_cast<int>(work.top) +
              (static_cast<int>(work.bottom - work.top) - current.height) / 2 +
              ::MulDiv(offset_y, dpi, 96);
  ApplyClampedBounds(hwnd, desired, monitor);
  return false;
}

bool RememberWindowBounds(HWND hwnd, const std::string& key) {
  if (key.empty() || ::IsWindow(hwnd) == FALSE) {
    return false;
  }
  WindowBounds bounds;
  if (!ReadWindowNormalBounds(hwnd, &bounds)) {
    return false;
  }
  g_saved[key] = bounds;
  const bool saved = PersistWindowGeometry();
  if (!saved) {
    ::OutputDebugStringW(
        L"[comfyhub] 窗口位置保存失败（下次仍会用默认位置）\n");
  }
  return saved;
}
