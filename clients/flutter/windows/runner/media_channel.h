#ifndef RUNNER_MEDIA_CHANNEL_H_
#define RUNNER_MEDIA_CHANNEL_H_

#include <windows.h>

#include <flutter/method_channel.h>
#include <flutter/standard_method_codec.h>
#include <flutter_texture_registrar.h>

#include <atomic>
#include <condition_variable>
#include <deque>
#include <functional>
#include <map>
#include <memory>
#include <mutex>
#include <string>
#include <thread>
#include <vector>

#include "media_player.h"
#include "speech.h"
#include "voice_recorder.h"

// Plays and records for the conversation.
class MediaChannel {
 public:
  MediaChannel(flutter::BinaryMessenger* messenger,
               FlutterDesktopTextureRegistrarRef textures);
  ~MediaChannel();

 private:
  using Result = flutter::MethodResult<flutter::EncodableValue>;

  void Handle(const flutter::MethodCall<flutter::EncodableValue>& call,
              std::unique_ptr<Result> result);
  void Open(const flutter::EncodableValue* arguments,
            std::unique_ptr<Result> result);
  // Runs work on its own thread; what it returns runs on this one.
  void Background(std::function<std::function<void()>()> work);
  // The same for speech, one after another.
  void Recognize(std::function<std::function<void()>()> work);
  void Run(const std::function<std::function<void()>()>& work);
  void Transcribe(const flutter::EncodableValue* arguments,
                  std::unique_ptr<Result> result);
  void Tick();

  static LRESULT CALLBACK WindowProc(HWND window, UINT message, WPARAM wparam,
                                     LPARAM lparam);

  struct Opening {
    int id;
    std::unique_ptr<Result> result;
    ULONGLONG since;
  };

  flutter::MethodChannel<flutter::EncodableValue> channel_;
  FlutterDesktopTextureRegistrarRef textures_;
  HWND window_ = nullptr;
  std::map<int, std::unique_ptr<MediaPlayer>> players_;
  std::vector<Opening> opening_;
  int last_ = 0;
  std::unique_ptr<VoiceRecorder> recorder_;
  std::vector<std::thread> workers_;
  std::mutex mutex_;
  std::vector<std::function<void()>> done_;

  SpeechPacks packs_;
  std::thread recognition_;
  std::deque<std::function<std::function<void()>()>> waiting_;
  std::condition_variable wake_;
  std::atomic<bool> closing_ = false;
};

#endif  // RUNNER_MEDIA_CHANNEL_H_
