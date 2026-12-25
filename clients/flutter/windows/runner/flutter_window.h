#ifndef RUNNER_FLUTTER_WINDOW_H_
#define RUNNER_FLUTTER_WINDOW_H_

#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>

#include <memory>
#include <string>

#include "invite_links.h"
#include "media_channel.h"
#include "message_notifications.h"
#include "video_frames.h"
#include "video_transcoder.h"
#include "win32_window.h"

// A window that does nothing but host a Flutter view.
class FlutterWindow : public Win32Window {
 public:
  // Creates a new FlutterWindow hosting a Flutter view running |project|.
  // |invite| is the invitation link it was started with, if any.
  FlutterWindow(const flutter::DartProject& project, std::string invite);
  virtual ~FlutterWindow();

 protected:
  // Win32Window:
  bool OnCreate() override;
  void OnDestroy() override;
  LRESULT MessageHandler(HWND window, UINT const message, WPARAM const wparam,
                         LPARAM const lparam) noexcept override;

 private:
  // The project to run.
  flutter::DartProject project_;
  std::string invite_;

  // The Flutter instance hosted by this window.
  std::unique_ptr<flutter::FlutterViewController> flutter_controller_;
  std::unique_ptr<MessageNotifications> notifications_;
  std::unique_ptr<InviteLinks> invites_;
  std::unique_ptr<VideoFrames> video_frames_;
  std::unique_ptr<MediaChannel> media_;
  std::unique_ptr<VideoTranscoder> transcoder_;
};

#endif  // RUNNER_FLUTTER_WINDOW_H_
