#include "message_notifications.h"

#include <shellapi.h>

#include <iterator>

#include "resource.h"

namespace {
constexpr UINT kNoticeId = 700;
constexpr UINT kNoticeCallback = WM_APP + 45;

NOTIFYICONDATAW IconData(HWND window) {
  NOTIFYICONDATAW data{};
  data.cbSize = sizeof(data);
  data.hWnd = window;
  data.uID = kNoticeId;
  return data;
}
}  // namespace

MessageNotifications::MessageNotifications(HWND window,
                                           flutter::BinaryMessenger* messenger)
    : window_(window),
      channel_(messenger, "2pchat/preview_notifications",
               &flutter::StandardMethodCodec::GetInstance()),
      engine_channel_(messenger, "2pchat/engine",
                      &flutter::StandardMethodCodec::GetInstance()) {
  channel_.SetMethodCallHandler([this](const auto& call, auto result) {
    const auto& method = call.method_name();
    if (method == "enable") {
      result->Success(flutter::EncodableValue(true));
    } else if (method == "clear" || method == "disable") {
      RemoveIcon();
      result->Success();
    } else if (method == "show") {
      if (const auto* text = std::get_if<std::string>(call.arguments())) {
        Show(*text);
      }
      result->Success();
    } else {
      result->NotImplemented();
    }
  });
  engine_channel_.SetMethodCallHandler([this](const auto& call, auto result) {
    if (call.method_name() != "oneTimeSecure") {
      result->NotImplemented();
      return;
    }
    const auto* enabled = std::get_if<bool>(call.arguments());
    if (SetWindowDisplayAffinity(window_, enabled && *enabled
                                              ? WDA_EXCLUDEFROMCAPTURE
                                              : WDA_NONE)) {
      result->Success();
    } else {
      result->Error("captureProtection", "Could not set display affinity");
    }
  });
}

MessageNotifications::~MessageNotifications() {
  channel_.SetMethodCallHandler(nullptr);
  engine_channel_.SetMethodCallHandler(nullptr);
  RemoveIcon();
}

void MessageNotifications::Show(const std::string& text) {
  if (text.empty() || text.size() > 512) {
    return;
  }
  auto notice = IconData(window_);
  if (!MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, text.c_str(), -1,
                           notice.szInfo,
                           static_cast<int>(std::size(notice.szInfo)))) {
    return;
  }
  if (!icon_added_) {
    auto icon = IconData(window_);
    icon.uFlags = NIF_ICON | NIF_TIP | NIF_MESSAGE;
    icon.uCallbackMessage = kNoticeCallback;
    icon.hIcon = LoadIconW(GetModuleHandleW(nullptr),
                           MAKEINTRESOURCEW(IDI_APP_ICON));
    wcscpy_s(icon.szTip, L"2PChat");
    if (!Shell_NotifyIconW(NIM_ADD, &icon)) {
      return;
    }
    icon_added_ = true;
  }

  notice.uFlags = NIF_INFO;
  notice.dwInfoFlags = NIIF_INFO | NIIF_RESPECT_QUIET_TIME;
  wcscpy_s(notice.szInfoTitle, L"2PChat");
  if (!Shell_NotifyIconW(NIM_MODIFY, &notice)) {
    RemoveIcon();
  }
}

bool MessageNotifications::HandleMessage(UINT message, WPARAM wparam,
                                         LPARAM lparam) const {
  if (message != kNoticeCallback || wparam != kNoticeId) {
    return false;
  }
  if (lparam == WM_LBUTTONUP || lparam == NIN_BALLOONUSERCLICK) {
    if (IsIconic(window_)) {
      ShowWindow(window_, SW_RESTORE);
    }
    SetForegroundWindow(window_);
  }
  return true;
}

void MessageNotifications::RemoveIcon() {
  if (icon_added_) {
    auto icon = IconData(window_);
    Shell_NotifyIconW(NIM_DELETE, &icon);
    icon_added_ = false;
  }
}
