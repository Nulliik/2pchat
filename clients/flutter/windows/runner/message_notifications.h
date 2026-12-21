#ifndef RUNNER_MESSAGE_NOTIFICATIONS_H_
#define RUNNER_MESSAGE_NOTIFICATIONS_H_

#include <windows.h>

#include <flutter/method_channel.h>
#include <flutter/standard_method_codec.h>

#include <string>

class MessageNotifications {
 public:
  MessageNotifications(HWND window, flutter::BinaryMessenger* messenger);
  ~MessageNotifications();

  bool HandleMessage(UINT message, WPARAM wparam, LPARAM lparam) const;

 private:
  void Show(const flutter::EncodableMap& arguments);
  void RemoveIcon();

  HWND window_;
  flutter::MethodChannel<flutter::EncodableValue> channel_;
  flutter::MethodChannel<flutter::EncodableValue> engine_channel_;
  bool icon_added_ = false;
};

#endif  // RUNNER_MESSAGE_NOTIFICATIONS_H_
