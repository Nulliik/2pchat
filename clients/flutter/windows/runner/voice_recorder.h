#ifndef RUNNER_VOICE_RECORDER_H_
#define RUNNER_VOICE_RECORDER_H_

#include <windows.h>

#include <atomic>
#include <cstdint>
#include <thread>
#include <vector>

struct VoiceRecording {
  std::vector<uint8_t> config;  // AudioSpecificConfig
  std::vector<uint8_t> data;    // AAC frames, one after another
  std::vector<int32_t> sizes;
  std::vector<uint8_t> levels;  // loudness of each 50 ms
  int64_t millis = 0;
};

// Records speech from the default microphone into memory.
class VoiceRecorder {
 public:
  static constexpr int kRate = 44100;

  VoiceRecorder();
  ~VoiceRecorder();

  // False if the microphone is missing or not allowed.
  bool Start();
  int64_t millis() const;
  int level() const { return level_; }
  bool failed() const { return failed_; }

  // Ends and encodes; blocks for as long as that takes.
  bool Stop(VoiceRecording* out);

 private:
  void Record(HANDLE ready);
  bool Encode(VoiceRecording* out);

  std::thread worker_;
  std::atomic<bool> running_{false};
  std::atomic<bool> failed_{false};
  std::atomic<bool> started_{false};
  std::atomic<int> level_{0};
  std::atomic<int64_t> count_{0};
  std::vector<int16_t> samples_;
};

#endif  // RUNNER_VOICE_RECORDER_H_
