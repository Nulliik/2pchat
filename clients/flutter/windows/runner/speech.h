#ifndef RUNNER_SPEECH_H_
#define RUNNER_SPEECH_H_

#include <atomic>
#include <cstdint>
#include <filesystem>
#include <map>
#include <mutex>
#include <optional>
#include <string>
#include <utility>
#include <vector>

struct tinyasr_file;
struct tinyasr_models;

// A pack of the catalog that a language needs and that is not here.
struct MissingPack {
  std::string code;
  std::string title;
  std::string name;
  std::string folder;
  int64_t bytes = 0;
  std::string languages;
  bool unsure = false;
};

struct SpeechPackInfo {
  std::string name;
  std::string languages;
  std::vector<std::string> codes;
  std::string folder;
  int64_t bytes = 0;
  int64_t raw = 0;
  bool installed = false;
  bool bundled = false;
};

// The speech models: one is a part of the application, the user downloads the
// others. All texts are UTF-8. Any thread may use it.
class SpeechPacks {
 public:
  // The files of the application, and the folder of what was downloaded.
  SpeechPacks(std::filesystem::path assets, std::filesystem::path folder);

  // The names of all languages by their codes.
  std::map<std::string, std::string> Languages();
  // The languages that need no download.
  std::vector<std::string> Ready();
  std::vector<SpeechPackInfo> List();
  bool Delete(const std::string& name);

  // The languages that may be detected, separated by commas.
  std::string Candidates();
  // The model of a language. If it is not here, says which pack has it.
  bool Weights(const std::string& code, bool unsure,
               std::vector<uint8_t>* weights,
               std::optional<MissingPack>* missing);
  bool Asset(const wchar_t* name, std::vector<uint8_t>* data) const;

 private:
  struct Pack {
    std::string name;
    int64_t bytes = 0;
    int64_t raw = 0;
    std::string sha256;
    std::vector<std::string> languages;
  };

  const std::vector<Pack>& Catalog();
  std::filesystem::path File(const Pack& pack) const;
  bool Has(const Pack& pack) const;
  static std::string Titles(const Pack& pack);

  const std::filesystem::path assets_;
  const std::filesystem::path folder_;
  std::once_flag read_;
  std::vector<Pack> catalog_;
};

// Makes 16 kHz mono of a sound that arrives in parts.
class SpeechSamples {
 public:
  // Calls full(samples, count) whenever the block is full; it returns false to
  // stop.
  template <typename Full>
  bool Add(const int16_t* pcm, size_t count, uint32_t rate, uint32_t channels,
           std::vector<float>* block, size_t limit, Full full) {
    for (size_t at = 0; at + channels <= count; at += channels) {
      int sum = 0;
      for (uint32_t i = 0; i < channels; ++i) sum += pcm[at + i];
      const float value = static_cast<float>(sum) / (32768.0f * channels);
      // Integrates over each interval of 16 kHz.
      uint32_t remaining = kRate;
      while (remaining > 0) {
        const uint32_t take =
            rate - phase_ < remaining ? rate - phase_ : remaining;
        weighted_ += take * value;
        phase_ += take;
        remaining -= take;
        if (phase_ < rate) continue;
        block->push_back(weighted_ / rate);
        weighted_ = 0;
        phase_ = 0;
        if (block->size() >= limit && !full()) return false;
      }
    }
    return true;
  }

  static constexpr uint32_t kRate = 16000;

 private:
  uint32_t phase_ = 0;
  float weighted_ = 0;
};

// Makes text of one recording. Neither the sound nor the text goes to a file.
class SpeechRecognizer {
 public:
  // Without a language it is detected. Ends early when stop is set.
  SpeechRecognizer(SpeechPacks* packs, std::string language,
                   const std::atomic<bool>* stop);
  ~SpeechRecognizer();
  SpeechRecognizer(const SpeechRecognizer&) = delete;
  SpeechRecognizer& operator=(const SpeechRecognizer&) = delete;

  // Takes 16-bit samples; false if it cannot go on, see missing().
  bool Add(const int16_t* pcm, size_t count, uint32_t rate, uint32_t channels);
  bool Finish(std::string* text);
  const std::optional<MissingPack>& missing() const { return missing_; }

 private:
  bool Flush();
  bool Begin();
  bool Drain();

  SpeechPacks* packs_;
  std::string language_;
  const std::atomic<bool>* stop_;
  SpeechSamples samples_;
  std::vector<float> block_;
  tinyasr_models* model_ = nullptr;
  tinyasr_file* file_ = nullptr;
  std::string text_;
  std::optional<MissingPack> missing_;
};

// The words of the recognizer's JSON, and whether each belongs to the one
// before it without a space.
std::vector<std::pair<std::string, bool>> SpeechWords(const std::string& json);

#endif  // RUNNER_SPEECH_H_
