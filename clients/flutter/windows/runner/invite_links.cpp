#include "invite_links.h"

#include <utility>

namespace {
constexpr char kPrefix[] = "twopchat://invite/";
constexpr size_t kMaxLength = 1024;
constexpr ULONG_PTR kForwarded = 0x32504356;  // Marks the data as a link.

bool IsInviteLink(const std::string& text) {
  return text.size() <= kMaxLength && text.rfind(kPrefix, 0) == 0;
}

bool SetText(HKEY root, const wchar_t* path, const wchar_t* name,
             const std::wstring& value) {
  return RegSetKeyValueW(root, path, name, REG_SZ, value.c_str(),
                         static_cast<DWORD>((value.size() + 1) *
                                            sizeof(wchar_t))) == ERROR_SUCCESS;
}
}  // namespace

std::string InviteLinkIn(const std::vector<std::string>& arguments) {
  for (const auto& argument : arguments) {
    if (IsInviteLink(argument)) {
      return argument;
    }
  }
  return {};
}

bool ForwardInviteLink(const wchar_t* window_class, const wchar_t* title,
                       const std::string& link) {
  const HWND window = FindWindowW(window_class, title);
  if (!window) {
    return false;
  }
  // Only the process the user just started may bring another window forward.
  DWORD process = 0;
  GetWindowThreadProcessId(window, &process);
  AllowSetForegroundWindow(process);
  COPYDATASTRUCT data{};
  data.dwData = kForwarded;
  data.cbData = static_cast<DWORD>(link.size());
  data.lpData = const_cast<char*>(link.data());
  DWORD_PTR taken = 0;
  return SendMessageTimeoutW(window, WM_COPYDATA, 0,
                             reinterpret_cast<LPARAM>(&data), SMTO_ABORTIFHUNG,
                             5000, &taken) != 0 &&
         taken != 0;
}

void RegisterInviteLinks() {
  std::wstring program(32768, L'\0');
  const DWORD length = GetModuleFileNameW(nullptr, program.data(),
                                          static_cast<DWORD>(program.size()));
  if (length == 0 || length >= program.size()) {
    return;
  }
  program.resize(length);
  // Written at every start: the application has no installer and may be moved.
  constexpr wchar_t kKey[] = L"Software\\Classes\\twopchat";
  if (SetText(HKEY_CURRENT_USER, kKey, nullptr, L"URL:2PChat invitation") &&
      SetText(HKEY_CURRENT_USER, kKey, L"URL Protocol", L"")) {
    SetText(HKEY_CURRENT_USER, L"Software\\Classes\\twopchat\\shell\\open\\command",
            nullptr, L"\"" + program + L"\" \"%1\"");
  }
}

InviteLinks::InviteLinks(flutter::BinaryMessenger* messenger,
                         std::string opened)
    : channel_(messenger, "2pchat/invite",
               &flutter::StandardMethodCodec::GetInstance()),
      opened_(std::move(opened)) {
  channel_.SetMethodCallHandler([this](const auto& call, auto result) {
    if (call.method_name() != "take") {
      result->NotImplemented();
    } else if (opened_.empty()) {
      result->Success();
    } else {
      result->Success(flutter::EncodableValue(std::exchange(opened_, {})));
    }
  });
}

InviteLinks::~InviteLinks() { channel_.SetMethodCallHandler(nullptr); }

bool InviteLinks::HandleMessage(HWND window, UINT message, LPARAM lparam) {
  if (message != WM_COPYDATA) {
    return false;
  }
  const auto* data = reinterpret_cast<const COPYDATASTRUCT*>(lparam);
  if (!data || data->dwData != kForwarded || !data->lpData ||
      data->cbData > kMaxLength) {
    return false;
  }
  std::string link(static_cast<const char*>(data->lpData), data->cbData);
  if (!IsInviteLink(link)) {
    return false;
  }
  opened_ = std::move(link);
  channel_.InvokeMethod("opened", nullptr);
  if (IsIconic(window)) {
    ShowWindow(window, SW_RESTORE);
  }
  SetForegroundWindow(window);
  return true;
}
