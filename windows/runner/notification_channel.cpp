#include "notification_channel.h"

#include <flutter/method_channel.h>
#include <flutter/standard_method_codec.h>

#include <windows.h>
#include <shellapi.h>

#include <cwchar>
#include <iterator>
#include <memory>
#include <string>

namespace {

/// 气泡点击的回调消息。
constexpr UINT kCallbackMessage = WM_APP + 0x51;
/// 自动收掉托盘图标的定时器。
constexpr UINT_PTR kIconTimerId = 0x7A11;
/// 托盘图标 id（每条通知复用同一个图标，提醒本身就是"临时挂出来"的）。
constexpr UINT kIconId = 1;
/// 图标最多挂 15 秒：够气泡显示完，又不至于在通知区域留一个常驻图标。
constexpr UINT kIconLifetimeMs = 15 * 1000;

HWND g_window = nullptr;
bool g_icon_added = false;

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

NOTIFYICONDATAW BaseIconData() {
  NOTIFYICONDATAW data{};
  data.cbSize = sizeof(data);
  data.hWnd = g_window;
  data.uID = kIconId;
  data.uCallbackMessage = kCallbackMessage;
  data.hIcon = ::LoadIconW(nullptr, IDI_INFORMATION);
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
        bool failed = false;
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
          const auto failed_it =
              args->find(flutter::EncodableValue("failed"));
          if (failed_it != args->end()) {
            if (const auto* flag = std::get_if<bool>(&failed_it->second)) {
              failed = *flag;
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
        data.dwInfoFlags = failed ? NIIF_ERROR : NIIF_INFO;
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
    UINT event = LOWORD(lparam);
#ifdef NIN_BALLOONUSERCLICK
    if (event == NIN_BALLOONUSERCLICK || event == WM_LBUTTONUP) {
#else
    if (event == WM_LBUTTONUP) {
#endif
      if (::IsIconic(hwnd)) {
        ::ShowWindow(hwnd, SW_RESTORE);
      }
      ::SetForegroundWindow(hwnd);
    }
    return true;
  }

  if (message == WM_TIMER && wparam == kIconTimerId) {
    RemoveNotificationIcon();
    return true;
  }
  return false;
}
