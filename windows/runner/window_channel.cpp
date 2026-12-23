#include "window_channel.h"

#include <flutter/method_channel.h>
#include <flutter/standard_method_codec.h>

#include <cerrno>
#include <cstdint>
#include <cstdlib>
#include <cwchar>
#include <iterator>
#include <limits>
#include <memory>
#include <string>

#include "window_geometry.h"

namespace {

/// 重试定时器（见头文件里的"为什么需要它"）。
constexpr UINT_PTR kRetryTimerId = 0x7B01;
constexpr UINT kRetryMs = 100;
/// 最多重试 2 秒：Shell 的通知宿主窗口通常在这个时间内收起。
constexpr int kMaxAttempts = 20;

HWND g_window = nullptr;
int g_attempt = 0;

bool IsForeground(HWND hwnd) { return ::GetForegroundWindow() == hwnd; }

/// 前台是不是 Shell 的通知界面（通知中心 / 气泡宿主）。
///
/// 用户在**通知中心里**点通知时，那个浮层不会因为点击而收起：它是 topmost 的，
/// 我们的窗口即使被切到前台，也还在浮层底下 —— 看起来就是"点了没反应"。
/// 它属于 `Windows.UI.Core.CoreWindow` 这个类（中文标题是「通知中心」/「新通知」，
/// 标题随语言变，所以只认类名）。
bool ForegroundIsShellNotificationUi() {
  const HWND foreground = ::GetForegroundWindow();
  if (foreground == nullptr) return false;
  wchar_t cls[128] = {0};
  ::GetClassNameW(foreground, cls, static_cast<int>(std::size(cls)));
  return ::wcscmp(cls, L"Windows.UI.Core.CoreWindow") == 0;
}

/// 给前台（Shell 的通知界面）发一个 Esc：通知中心 / 气泡都会收起。
///
/// 只在 [ForegroundIsShellNotificationUi] 成立时调用 —— 这条按键会送到当前前台窗口，
/// 所以必须先确认前台确实是通知界面。
void DismissShellNotificationUi() {
  INPUT inputs[2] = {};
  inputs[0].type = INPUT_KEYBOARD;
  inputs[0].ki.wVk = VK_ESCAPE;
  inputs[1].type = INPUT_KEYBOARD;
  inputs[1].ki.wVk = VK_ESCAPE;
  inputs[1].ki.dwFlags = KEYEVENTF_KEYUP;
  ::SendInput(std::size(inputs), inputs, sizeof(INPUT));
  ::Sleep(150);
}

/// 只允许操作本进程自己的窗口：句柄由 Dart 侧传回来，不能变成"关掉别的应用"
/// 的入口。
bool IsOwnedWindow(HWND hwnd) {
  if (hwnd == nullptr || ::IsWindow(hwnd) == FALSE) return false;
  DWORD process_id = 0;
  ::GetWindowThreadProcessId(hwnd, &process_id);
  return process_id == ::GetCurrentProcessId();
}

const flutter::EncodableValue* FindArg(const flutter::EncodableMap& args,
                                       const char* name) {
  const auto it = args.find(flutter::EncodableValue(name));
  return it == args.end() ? nullptr : &it->second;
}

bool ReadInt(const flutter::EncodableValue& value, int* out) {
  if (const auto* v = std::get_if<int32_t>(&value)) {
    *out = *v;
    return true;
  }
  if (const auto* v = std::get_if<int64_t>(&value)) {
    if (*v < std::numeric_limits<int>::min() ||
        *v > std::numeric_limits<int>::max()) {
      return false;
    }
    *out = static_cast<int>(*v);
    return true;
  }
  return false;
}

/// 句柄以十六进制字符串传递：Dart 的 int 与 StandardMethodCodec 的
/// int32 / int64 分支不必在这里再猜一遍，64 位地址也不会被截断。
bool ReadWindowHandle(const flutter::EncodableValue& value, HWND* out) {
  const auto* text = std::get_if<std::string>(&value);
  if (text == nullptr || text->empty()) return false;
  errno = 0;
  char* end = nullptr;
  const unsigned long long raw =
      std::strtoull(text->c_str(), &end, 16);
  if (errno != 0 || end == text->c_str() || *end != '\0' || raw == 0) {
    return false;
  }
  *out = reinterpret_cast<HWND>(static_cast<uintptr_t>(raw));
  return true;
}

/// 读写窗口外框用的 `{x, y, width, height}`（物理像素）。
bool ReadBoundsMap(const flutter::EncodableValue& value, WindowBounds* out) {
  const auto* map = std::get_if<flutter::EncodableMap>(&value);
  if (map == nullptr) return false;
  const auto* x = FindArg(*map, "x");
  const auto* y = FindArg(*map, "y");
  const auto* width = FindArg(*map, "width");
  const auto* height = FindArg(*map, "height");
  if (x == nullptr || y == nullptr || width == nullptr || height == nullptr) {
    return false;
  }
  if (!ReadInt(*x, &out->x) || !ReadInt(*y, &out->y) ||
      !ReadInt(*width, &out->width) || !ReadInt(*height, &out->height)) {
    return false;
  }
  return out->width > 0 && out->height > 0;
}

flutter::EncodableValue BoundsToEncodable(const WindowBounds& bounds) {
  flutter::EncodableMap map;
  map[flutter::EncodableValue("x")] = flutter::EncodableValue(bounds.x);
  map[flutter::EncodableValue("y")] = flutter::EncodableValue(bounds.y);
  map[flutter::EncodableValue("width")] =
      flutter::EncodableValue(bounds.width);
  map[flutter::EncodableValue("height")] =
      flutter::EncodableValue(bounds.height);
  return flutter::EncodableValue(std::move(map));
}

/// 把窗口显示出来并请求前台。最小化的先还原（还原本身就有机会把窗口带到前面）。
void BringToFront(HWND hwnd) {
  if (::IsIconic(hwnd)) {
    ::ShowWindow(hwnd, SW_RESTORE);
  } else if (::IsWindowVisible(hwnd) == FALSE) {
    ::ShowWindow(hwnd, SW_SHOW);
  }
  ::BringWindowToTop(hwnd);
  ::SetForegroundWindow(hwnd);
}

void Tick(HWND hwnd) {
  if (hwnd == nullptr || IsForeground(hwnd)) {
    ::KillTimer(hwnd, kRetryTimerId);
    return;
  }
  if (++g_attempt >= kMaxAttempts) {
    ::KillTimer(hwnd, kRetryTimerId);
    // 既然拿不到前台，至少让任务栏闪一下，别让用户以为没反应。
    FLASHWINFO flash{};
    flash.cbSize = sizeof(flash);
    flash.hwnd = hwnd;
    flash.dwFlags = FLASHW_ALL | FLASHW_TIMERNOFG;
    ::FlashWindowEx(&flash);
    return;
  }
  BringToFront(hwnd);
}

/// 在自己窗口的**标题栏**上注入一次真实点击，借"用户点击"把窗口激活。
///
/// 为什么需要这一步：后台进程调 `SetForegroundWindow` 会被前台锁拒绝，
/// 只有"本进程收到了最后一次输入"才放行。点击通知的输入落在 Shell 的通知宿主上，
/// 不是我们。于是这里换成"让用户点我们的标题栏"：先把窗口置顶（不改前台，
/// 保证点得到），再注入一次左键按下/抬起 —— 系统把它当成一次真实点击，
/// 窗口因此获得前台（`WM_NCLBUTTONDOWN` 打在我们的标题栏上，不会触发任何界面动作）。
///
/// 两条硬约束：
///   · 点之前先 `WindowFromPoint` 确认那个像素真的是我们的窗口，否则一个字节都不发；
///   · 点完把光标放回原处、并取消置顶（不许让窗口永远压在别人上面）。
bool ClickCaptionToActivate(HWND hwnd) {
  if (::IsWindowVisible(hwnd) == FALSE) return false;
  // 置顶但不激活：只为了"确保这一点上是我们"。
  if (::SetWindowPos(hwnd, HWND_TOPMOST, 0, 0, 0, 0,
                     SWP_NOSIZE | SWP_NOMOVE | SWP_NOACTIVATE) == FALSE) {
    return false;
  }
  RECT rect{};
  ::GetWindowRect(hwnd, &rect);
  const int caption = ::GetSystemMetrics(SM_CYCAPTION);
  POINT point{};
  point.x = (rect.left + rect.right) / 2;
  point.y = rect.top + (caption > 0 ? caption / 2 : 8);
  const HWND at_point = ::WindowFromPoint(point);
  if (at_point != hwnd) {
    // 这一点上压着别的窗口（例如 Shell 的通知浮层）：别乱点，恢复原来的层级。
    ::SetWindowPos(hwnd, HWND_NOTOPMOST, 0, 0, 0, 0,
                   SWP_NOSIZE | SWP_NOMOVE | SWP_NOACTIVATE);
    return false;
  }
  POINT saved{};
  ::GetCursorPos(&saved);
  ::SetCursorPos(point.x, point.y);
  ::Sleep(40);
  INPUT inputs[2] = {};
  inputs[0].type = INPUT_MOUSE;
  inputs[0].mi.dwFlags = MOUSEEVENTF_LEFTDOWN;
  inputs[1].type = INPUT_MOUSE;
  inputs[1].mi.dwFlags = MOUSEEVENTF_LEFTUP;
  ::SendInput(std::size(inputs), inputs, sizeof(INPUT));
  ::Sleep(40);
  ::SetCursorPos(saved.x, saved.y);
  // 取消置顶但**不激活**：不打断刚刚拿到的前台。
  ::SetWindowPos(hwnd, HWND_NOTOPMOST, 0, 0, 0, 0,
                 SWP_NOSIZE | SWP_NOMOVE | SWP_NOACTIVATE);
  return IsForeground(hwnd);
}

/// 把一个已存在的本进程窗口带回前台；普通 / 最小化 / 最大化状态都保持。
///
/// 主窗口的 `BringMainWindowToFront` 还要处理通知中心浮层与重试定时器；
/// 独立详情窗由主窗内的用户点击触发，先直接请求前台，仍被前台锁拒绝时再
/// 复用同一条标题栏点击兜底。
bool BringOwnedWindowToFront(HWND hwnd) {
  if (!IsOwnedWindow(hwnd)) return false;
  if (::IsIconic(hwnd)) {
    ::ShowWindow(hwnd, SW_RESTORE);
  } else if (::IsWindowVisible(hwnd) == FALSE) {
    ::ShowWindow(hwnd, SW_SHOW);
  }
  ::BringWindowToTop(hwnd);
  ::SetForegroundWindow(hwnd);
  if (!IsForeground(hwnd)) {
    ClickCaptionToActivate(hwnd);
  }
  return IsForeground(hwnd);
}

}  // namespace

void BringMainWindowToFront() {
  HWND hwnd = g_window;
  if (hwnd == nullptr) return;
  BringToFront(hwnd);
  // 用户是在通知中心里点的：那个浮层不会自己收起，会把我们的窗口盖住。
  if (!IsForeground(hwnd) && ForegroundIsShellNotificationUi()) {
    DismissShellNotificationUi();
    BringToFront(hwnd);
  }
  // 还没有前台权限时 SetForegroundWindow 会被拒：借一次"点自己标题栏"来激活。
  if (!IsForeground(hwnd)) {
    ClickCaptionToActivate(hwnd);
  }
  if (!IsForeground(hwnd)) {
    // Shell 的通知宿主窗口收起要一点时间，按 100ms 重试（见头文件）。
    g_attempt = 0;
    ::SetTimer(hwnd, kRetryTimerId, kRetryMs, nullptr);
  }
}

void RegisterWindowChannel(flutter::BinaryMessenger* messenger, HWND window) {
  g_window = window;
  auto channel =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          messenger, "comfyhub/window",
          &flutter::StandardMethodCodec::GetInstance());

  channel->SetMethodCallHandler(
      [](const flutter::MethodCall<flutter::EncodableValue>& call,
         std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
             result) {
        const std::string& method = call.method_name();
        if (method == "bringToFront") {
          HWND target = g_window;
          bool explicit_handle = false;
          const auto* args =
              std::get_if<flutter::EncodableMap>(call.arguments());
          if (args != nullptr) {
            const auto* handle_value = FindArg(*args, "handle");
            if (handle_value != nullptr) {
              explicit_handle = true;
              if (!ReadWindowHandle(*handle_value, &target) ||
                  !IsOwnedWindow(target)) {
                result->Success(flutter::EncodableValue(false));
                return;
              }
            }
          }
          if (target == nullptr) {
            result->Success(flutter::EncodableValue(false));
            return;
          }
          if (explicit_handle) {
            result->Success(
                flutter::EncodableValue(BringOwnedWindowToFront(target)));
            return;
          }
          BringMainWindowToFront();
          result->Success(flutter::EncodableValue(IsForeground(target)));
          return;
        }

        if (method != "restoreWindow" && method != "saveWindow") {
          result->NotImplemented();
          return;
        }

        const auto* args =
            std::get_if<flutter::EncodableMap>(call.arguments());
        if (args == nullptr) {
          result->Success(flutter::EncodableValue(false));
          return;
        }
        const auto* key_value = FindArg(*args, "key");
        const auto* handle_value = FindArg(*args, "handle");
        const auto* key =
            key_value == nullptr ? nullptr : std::get_if<std::string>(key_value);
        HWND target = nullptr;
        if (key == nullptr || key->empty() || handle_value == nullptr ||
            !ReadWindowHandle(*handle_value, &target) ||
            !IsOwnedWindow(target)) {
          result->Success(flutter::EncodableValue(false));
          return;
        }

        if (method == "saveWindow") {
          // placed 是开窗时原生侧摆好的外框；当前外框和它一模一样就不写回
          // 共享记忆（只是同类型错位出来的位置）。成功返回窗口此刻的外框。
          WindowBounds placed;
          const WindowBounds* placed_ptr = nullptr;
          const auto* placed_value = FindArg(*args, "placed");
          if (placed_value != nullptr) {
            if (!ReadBoundsMap(*placed_value, &placed)) {
              result->Success(flutter::EncodableValue(false));
              return;
            }
            placed_ptr = &placed;
          }
          WindowBounds current;
          if (!RememberWindowBounds(target, *key, placed_ptr, &current)) {
            result->Success(flutter::EncodableValue(false));
            return;
          }
          result->Success(
              flutter::EncodableValue(BoundsToEncodable(current)));
          return;
        }

        int step_x = 0;
        int step_y = 0;
        const auto* step_x_value = FindArg(*args, "stepX");
        const auto* step_y_value = FindArg(*args, "stepY");
        if (step_x_value != nullptr && !ReadInt(*step_x_value, &step_x)) {
          result->Success(flutter::EncodableValue(false));
          return;
        }
        if (step_y_value != nullptr && !ReadInt(*step_y_value, &step_y)) {
          result->Success(flutter::EncodableValue(false));
          return;
        }
        // 同类型当前还开着的窗口：候选位置被它们占着时，原生侧往右下让开。
        std::vector<HWND> avoid;
        const auto* avoid_value = FindArg(*args, "avoid");
        if (avoid_value != nullptr) {
          const auto* list =
              std::get_if<flutter::EncodableList>(avoid_value);
          if (list == nullptr) {
            result->Success(flutter::EncodableValue(false));
            return;
          }
          for (const auto& entry : *list) {
            HWND other = nullptr;
            if (ReadWindowHandle(entry, &other) && IsOwnedWindow(other)) {
              avoid.push_back(other);
            }
          }
        }
        WindowBounds placed;
        if (!RestoreOrPlaceWindow(target, g_window, *key, step_x, step_y,
                                 avoid, &placed)) {
          result->Success(flutter::EncodableValue(false));
          return;
        }
        result->Success(flutter::EncodableValue(BoundsToEncodable(placed)));
      });

  // 通道要活到进程结束（runner 只在启动时注册一次），与官方插件写法一致。
  channel.release();
}

bool HandleWindowMessage(HWND hwnd, UINT message, WPARAM wparam,
                         LPARAM lparam) {
  if (message == WM_TIMER && wparam == kRetryTimerId) {
    Tick(hwnd);
    return true;
  }
  return false;
}
