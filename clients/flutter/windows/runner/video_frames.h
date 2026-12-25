#ifndef RUNNER_VIDEO_FRAMES_H_
#define RUNNER_VIDEO_FRAMES_H_

#include <windows.h>

#include <mfidl.h>
#include <mfreadwrite.h>
#include <wrl/client.h>

#include <flutter/method_channel.h>
#include <flutter/standard_method_codec.h>

#include <string>

// Decodes the beginning of a video the user chose into small frames for a
// sticker. Only one video is open at a time.
class VideoFrames {
 public:
  explicit VideoFrames(flutter::BinaryMessenger* messenger);
  ~VideoFrames();

 private:
  bool Open(long long handle, const std::string& path, int side,
            int64_t* millis);
  // Returns an empty value at the end of the video.
  flutter::EncodableValue Next(int64_t at_millis, bool seek);
  void Close();

  flutter::MethodChannel<flutter::EncodableValue> channel_;
  Microsoft::WRL::ComPtr<IMFSourceReader> reader_;
  bool started_ = false;
  int side_ = 0;
  int rotation_ = 0;
};

#endif  // RUNNER_VIDEO_FRAMES_H_
