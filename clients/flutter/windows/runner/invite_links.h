#ifndef RUNNER_INVITE_LINKS_H_
#define RUNNER_INVITE_LINKS_H_

#include <windows.h>

#include <flutter/method_channel.h>
#include <flutter/standard_method_codec.h>

#include <string>
#include <vector>

// The twopchat://invite link among the command line arguments, or an empty
// string.
std::string InviteLinkIn(const std::vector<std::string>& arguments);

// Hands the link to a window of this application that is already open. Returns
// whether there was one.
bool ForwardInviteLink(const wchar_t* window_class, const wchar_t* title,
                       const std::string& link);

// Makes this executable open twopchat:// links for the current user.
void RegisterInviteLinks();

// Hands invitation links to Dart, which checks them.
class InviteLinks {
 public:
  InviteLinks(flutter::BinaryMessenger* messenger, std::string opened);
  ~InviteLinks();

  // Takes a link forwarded by another process.
  bool HandleMessage(HWND window, UINT message, LPARAM lparam);

 private:
  flutter::MethodChannel<flutter::EncodableValue> channel_;
  std::string opened_;
};

#endif  // RUNNER_INVITE_LINKS_H_
