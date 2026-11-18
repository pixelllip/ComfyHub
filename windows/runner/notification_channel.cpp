#include "notification_channel.h"

#include <flutter/method_channel.h>
#include <flutter/standard_method_codec.h>

#include <windows.h>
#include <shellapi.h>

#include <cwchar>
#include <iterator>
#include <memory>
#include <string>

#include "resource.h"

namespace {

/// 气泡点击 / 托盘图标的回调消息。
constexpr UINT kCallbackMessage = WM_APP + 0x51;
/// 自动收掉托盘图标的定时器。
constexpr UINT_PTR kIconTimerId = 0x7A11;
/// "把窗口叫回前台"的重试定时器。
constexpr UINT_PTR kActivateTimerId = 0x7A12;
/// 托盘图标 id（每条通知复用同一个图标，提醒本身就是"临时挂出来"的）。
constexpr UINT kIconId = 1;
/// 图标最多挂 5 分钟。
///
/// 不能像早先那样 15 秒就收：Windows 10/11 会把气泡转成"通知中心"里的一条，
/// 用户常常过一阵才去点它。图标一撤，那条通知就再也点不回来了。
constexpr UINT kIconLifetimeMs = 5 * 60 * 1000;
/// 切前台的重试节奏。
///
/// 点击通知的那一刻，前台是 Shell 的通知宿主窗口（"新通知"），它属于别的进程：
/// 直接切、挂输入队列都会被拒（`AttachThreadInput` 回 ERROR_ACCESS_DENIED）。
/// 那个窗口收起后前台才回到普通应用，挂输入队列这一招才有用 —— 所以要连着一阵子试，
/// 不是试一次就算。200ms × 25 = 5 秒，够通知宿主收完，又不至于在后台空转太久。
constexpr UINT kActivateRetryMs = 200;
constexpr int kActivateMaxAttempts = 25;

HWND g_window = nullptr;
bool g_icon_added = false;
int g_activate_attempt = 0;

std::wstring Widen(const std::string& text) {
  if (text.empty()) return std::wstring();
  const int length = ::MultiByteToWideChar(CP_UTF8, 0, text.data(),
                                           static_cast<int>(text.size()),
                                           nullptr, 0);
  if (length <= 0) return std::wstring();
  std::wstring wide(static_cast<size_t>(length), L'\0');
  ::MultiByteToWideChar(CP_UTF8, 0, text.data(), static_cast<int>(text.size()),
                        wide.data(), length);
  return wide;
}

/// 从 exe 自己的资源里取应用图标。
///
/// 之前用的是 `IDI_INFORMATION`（系统那个蓝圆圈里的「i」）：通知上看着像系统提示，
/// 不像 ComfyHub 发出来的。取不到就退回系统默认应用图标，不拿信息图标凑合。
HICON LoadAppIcon(int width, int height) {
  HICON icon = static_cast<HICON>(
      ::LoadImageW(::GetModuleHandleW(nullptr), MAKEINTRESOURCEW(IDI_APP_ICON),
                   IMAGE_ICON, width, height, LR_DEFAULTCOLOR));
  if (icon != nullptr) return icon;
  return ::LoadIconW(nullptr, IDI_APPLICATION);
}

/// 托盘区用的小图标（跟通知区域里别的图标一样大）。
HICON SmallAppIcon() {
  static HICON icon =
      LoadAppIcon(::GetSystemMetrics(SM_CXSMICON), ::GetSystemMetrics(SM_CYSMICON));
  return icon;
}

/// 气泡正文里那张图用的大图标。
HICON LargeAppIcon() {
  static HICON icon =
      LoadAppIcon(::GetSystemMetrics(SM_CXICON), ::GetSystemMetrics(SM_CYICON));
  return icon;
}

NOTIFYICONDATAW BaseIconData() {
  NOTIFYICONDATAW data{};
  data.cbSize = sizeof(data);
  data.hWnd = g_window;
  data.uID = kIconId;
  data.uCallbackMessage = kCallbackMessage;
  data.hIcon = SmallAppIcon();
  ::wcsncpy_s(data.szTip, std::size(data.szTip), L"ComfyHub", _TRUNCATE);
  return data;
}

bool EnsureIcon() {
  if (g_icon_added) return true;
  if (g_window == nullptr) return false;
  NOTIFYICONDATAW data = BaseIconData();
  data.uFlags = NIF_ICON | NIF_TIP | NIF_MESSAGE;
  if (::Shell_NotifyIconW(NIM_ADD, &data) == FALSE) return false;
  g_icon_added = true;
  return true;
}

bool IsForeground(HWND hwnd) { return ::GetForegroundWindow() == hwnd; }

/// 挂到"当前前台线程"的输入队列上再切。
///
/// 系统只把切换前台的权限交给"刚收到输入的进程"；通知点击是 Shell 收的输入，
/// 不挂输入队列时 `SetForegroundWindow` 会被静默拒绝（窗口只在任务栏闪一下）。
bool AttachAndActivate(HWND hwnd) {
  const HWND foreground = ::GetForegroundWindow();
  const DWORD foreground_thread =
      foreground != nullptr ? ::GetWindowThreadProcessId(foreground, nullptr) : 0;
  const DWORD this_thread = ::GetCurrentThreadId();
  if (foreground_thread == 0 || foreground_thread == this_thread) {
    return ::SetForegroundWindow(hwnd) != FALSE && IsForeground(hwnd);
  }
  if (::AttachThreadInput(this_thread, foreground_thread, TRUE) == FALSE) {
    return false;
  }
  ::BringWindowToTop(hwnd);
  ::SetForegroundWindow(hwnd);
  ::SetActiveWindow(hwnd);
  ::AttachThreadInput(this_thread, foreground_thread, FALSE);
  return IsForeground(hwnd);
}

/// 把主窗口叫回前台的一次尝试。按 attempt 从轻到重换招：
///   常态：直接切 / 挂输入队列 交替试；
///   第 8 次：最小化再还原（还原在 shell 眼里是一次激活，前台锁会放过它）；
///   第 12 次：闪任务栏，至少让用户知道有东西在等他；
///   之后继续按节奏试 —— Shell 的通知宿主窗口收起后，前台才回到普通应用，
///   挂输入队列那一招才有用。
bool BringToForegroundAttempt(HWND hwnd, int attempt) {
  if (::IsIconic(hwnd)) {
    ::ShowWindow(hwnd, SW_RESTORE);
  } else if (::IsWindowVisible(hwnd) == FALSE) {
    ::ShowWindow(hwnd, SW_SHOW);
  }

  if (attempt == 8) {
    if (::IsIconic(hwnd) == FALSE) {
      ::ShowWindow(hwnd, SW_MINIMIZE);
    }
    ::ShowWindow(hwnd, SW_RESTORE);
    ::SetForegroundWindow(hwnd);
  } else if (attempt == 12) {
    FLASHWINFO flash{};
    flash.cbSize = sizeof(flash);
    flash.hwnd = hwnd;
    flash.dwFlags = FLASHW_ALL | FLASHW_TIMERNOFG;
    ::FlashWindowEx(&flash);
    ::SetForegroundWindow(hwnd);
  } else if (attempt % 2 == 0) {
    ::BringWindowToTop(hwnd);
    ::SetForegroundWindow(hwnd);
  } else {
    AttachAndActivate(hwnd);
  }
  return IsForeground(hwnd);
}

/// 收到点击：先立刻试一次，没成就挂定时器继续试
/// （点击那一刻前台还是 Shell 的提示窗，见 `BringToForegroundAttempt` 的注释）。
void StartActivation(HWND hwnd) {
  g_activate_attempt = 0;
  if (BringToForegroundAttempt(hwnd, g_activate_attempt)) return;
  ::SetTimer(hwnd, kActivateTimerId, kActivateRetryMs, nullptr);
}

void TickActivation() {
  if (g_window == nullptr) return;
  if (IsForeground(g_window) || g_activate_attempt >= kActivateMaxAttempts) {
    ::KillTimer(g_window, kActivateTimerId);
    return;
  }
  ++g_activate_attempt;
  if (BringToForegroundAttempt(g_window, g_activate_attempt) ||
      g_activate_attempt >= kActivateMaxAttempts) {
    ::KillTimer(g_window, kActivateTimerId);
  }
}

}  // namespace

void RemoveNotificationIcon() {
  if (g_window != nullptr) {
    ::KillTimer(g_window, kIconTimerId);
  }
  if (!g_icon_added || g_window == nullptr) {
    g_icon_added = false;
    return;
  }
  NOTIFYICONDATAW data = BaseIconData();
  data.uFlags = 0;
  ::Shell_NotifyIconW(NIM_DELETE, &data);
  g_icon_added = false;
}

void RegisterNotificationChannel(flutter::BinaryMessenger* messenger,
                                 HWND window) {
  g_window = window;
  auto channel =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          messenger, "comfyhub/notifications",
          &flutter::StandardMethodCodec::GetInstance());

  channel->SetMethodCallHandler(
      [](const flutter::MethodCall<flutter::EncodableValue>& call,
         std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
             result) {
        const std::string& method = call.method_name();

        if (method == "requestPermission") {
          // Windows 没有 Android 13 那种运行时通知权限：能否显示由系统设置决定，
          // 这里只能回 true（Dart 侧也只需要"要不要弹系统权限弹窗"这一个结论）。
          result->Success(flutter::EncodableValue(true));
          return;
        }

        if (method != "showReply") {
          result->NotImplemented();
          return;
        }

        std::string title;
        std::string body;
        if (const auto* args =
                std::get_if<flutter::EncodableMap>(call.arguments())) {
          const auto title_it =
              args->find(flutter::EncodableValue("title"));
          if (title_it != args->end()) {
            if (const auto* text = std::get_if<std::string>(&title_it->second)) {
              title = *text;
            }
          }
          const auto body_it = args->find(flutter::EncodableValue("body"));
          if (body_it != args->end()) {
            if (const auto* text = std::get_if<std::string>(&body_it->second)) {
              body = *text;
            }
          }
        }

        if (g_window == nullptr) {
          result->Success(flutter::EncodableValue(false));
          return;
        }
        if (!EnsureIcon()) {
          result->Success(flutter::EncodableValue(false));
          return;
        }

        NOTIFYICONDATAW data = BaseIconData();
        data.uFlags = NIF_INFO | NIF_ICON | NIF_TIP;
        // 气泡正文里那张大图用**应用自己的图标**（`NIIF_USER` + `hBalloonIcon`）。
        // 用 `NIIF_INFO` / `NIIF_ERROR` 会把系统的信息 / 错误图标画上去，
        // 用户看到的就是一个跟 ComfyHub 无关的蓝圆圈「i」。
        // 成败不再靠图标区分（成功 / 失败由标题与正文说清楚），图标一律是本应用的。
        data.dwInfoFlags = NIIF_USER;
        data.hBalloonIcon = LargeAppIcon();
        const std::wstring wide_title = Widen(title);
        const std::wstring wide_body = Widen(body);
        ::wcsncpy_s(
            data.szInfoTitle, std::size(data.szInfoTitle),
            wide_title.empty() ? L"AI 工作台" : wide_title.c_str(), _TRUNCATE);
        ::wcsncpy_s(
            data.szInfo, std::size(data.szInfo),
            wide_body.empty() ? L"这一轮已经结束。" : wide_body.c_str(),
            _TRUNCATE);

        BOOL shown = ::Shell_NotifyIconW(NIM_MODIFY, &data);
        if (shown == FALSE) {
          // 图标可能被系统 / 资源管理器重启收掉了：补一次 NIM_ADD 再试。
          RemoveNotificationIcon();
          if (EnsureIcon()) {
            shown = ::Shell_NotifyIconW(NIM_MODIFY, &data);
          }
        }
        if (shown == FALSE) {
          // 有的系统版本不认自定义气泡图标：退回系统信息图标，至少把提醒发出去。
          data.dwInfoFlags = NIIF_INFO;
          data.hBalloonIcon = nullptr;
          shown = ::Shell_NotifyIconW(NIM_MODIFY, &data);
        }
        if (shown != FALSE) {
          ::SetTimer(g_window, kIconTimerId, kIconLifetimeMs, nullptr);
        }
        result->Success(flutter::EncodableValue(shown != FALSE));
      });

  // 通道要活到进程结束（runner 只在启动时注册一次），与官方插件写法一致。
  channel.release();
}

bool HandleNotificationMessage(HWND hwnd, UINT message, WPARAM wparam,
                               LPARAM lparam) {
  if (message == kCallbackMessage) {
    const UINT event = LOWORD(lparam);
    const bool clicked = event == NIN_BALLOONUSERCLICK ||
                         event == WM_LBUTTONUP || event == NIN_SELECT;
    if (clicked) {
      // 通知已经被看过：把托盘图标收掉，再把窗口叫回前台。
      RemoveNotificationIcon();
      StartActivation(hwnd);
    }
    return true;
  }

  if (message == WM_TIMER && wparam == kIconTimerId) {
    RemoveNotificationIcon();
    return true;
  }

  if (message == WM_TIMER && wparam == kActivateTimerId) {
    TickActivation();
    return true;
  }
  return false;
}
