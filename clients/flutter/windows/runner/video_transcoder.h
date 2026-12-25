#ifndef RUNNER_VIDEO_TRANSCODER_H_
#define RUNNER_VIDEO_TRANSCODER_H_

#include <flutter/method_channel.h>
#include <flutter/standard_method_codec.h>

#include <atomic>
#include <memory>
#include <string>
#include <thread>

// Cuts and compresses a video the user chose, into H.264 and AAC. The result
// goes into the engine's memory, which seals it; nothing is written to the
// disk.
class VideoTranscoder {
 public:
  explicit VideoTranscoder(flutter::BinaryMessenger* messenger);
  ~VideoTranscoder();

 private:
  struct Job {
    std::wstring path;
    int64_t from = 0;  // in units of 100 ns
    int64_t to = 0;
    int side = 0;  // the shorter one, or 0 to keep it
    int bitrate = 0;
    std::atomic<bool> cancelled{false};
    std::atomic<bool> finished{false};
    std::atomic<double> progress{0};
    long long draft = -1;  // what was made; valid once finished
    std::thread worker;
  };

  static bool Convert(Job* job, struct IStream* target);
  static void Run(Job* job);
  void Stop();

  flutter::MethodChannel<flutter::EncodableValue> channel_;
  std::unique_ptr<Job> job_;
};

#endif  // RUNNER_VIDEO_TRANSCODER_H_
