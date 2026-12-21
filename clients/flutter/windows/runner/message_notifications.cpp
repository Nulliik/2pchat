#include "message_notifications.h"

#include <shellapi.h>

#include <algorithm>
#include <string>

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

std::wstring TextOf(const flutter::EncodableMap& notice, const char* key) {
  const auto entry = notice.find(flutter::EncodableValue(key));
  if (entry == notice.end()) {
    return {};
  }
  const auto* text = std::get_if<std::string>(&entry->second);
  if (!text || text->empty()) {
    return {};
  }
  const int size = static_cast<int>(text->size());
  std::wstring wide(
      MultiByteToWideChar(CP_UTF8, 0, text->data(), size, nullptr, 0), L'\0');
  MultiByteToWideChar(CP_UTF8, 0, text->data(), size, wide.data(),
                      static_cast<int>(wide.size()));
  return wide;
}

// Copies as much of the text as fits, without half of a surrogate pair.
template <size_t N>
void CopyText(const std::wstring& text, wchar_t (&field)[N]) {
  size_t length = std::min(text.size(), N - 1);
  if (length < text.size() && length > 0 &&
      IS_HIGH_SURROGATE(text[length - 1])) {
    --length;
  }
  std::copy_n(text.data(), length, field);
  field[length] = L'\0';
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
      if (const auto* notice =
              std::get_if<flutter::EncodableMap>(call.arguments())) {
        Show(*notice);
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

void MessageNotifications::Show(const flutter::EncodableMap& arguments) {
  const std::wstring message = TextOf(arguments, "message");
  if (message.empty()) {
    return;
  }
  const std::wstring title = TextOf(arguments, "title");
  auto notice = IconData(window_);
  CopyText(message, notice.szInfo);
  CopyText(title.empty() ? L"2PChat" : title, notice.szInfoTitle);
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
