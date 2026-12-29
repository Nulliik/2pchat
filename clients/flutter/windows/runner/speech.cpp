#include "speech.h"

#include <windows.h>

#include <bcrypt.h>

#include <algorithm>
#include <fstream>
#include <sstream>
#include <system_error>
#include <thread>

#include "tinyasr.h"
#include "tinylid.h"

namespace {

constexpr size_t kBlock = SpeechSamples::kRate * 20;
// A little silence protects the first and the last word.
constexpr size_t kPadding = SpeechSamples::kRate / 2;
// Below this the detected language is only a guess.
constexpr float kSure = 0.6f;
// Ukrainian shares the model with Russian and English, but is manual only.
constexpr const char* kBundled[] = {"ru", "en", "uk"};
constexpr const char* kManual = "uk";

bool Bundled(const std::string& code) {
  return std::find(std::begin(kBundled), std::end(kBundled), code) !=
         std::end(kBundled);
}

std::string Utf8(const std::wstring& text) {
  if (text.empty()) return std::string();
  const int length = static_cast<int>(text.size());
  const int size = WideCharToMultiByte(CP_UTF8, 0, text.data(), length, nullptr,
                                       0, nullptr, nullptr);
  std::string out(size, '\0');
  WideCharToMultiByte(CP_UTF8, 0, text.data(), length, out.data(), size,
                      nullptr, nullptr);
  return out;
}

// The name of a language as Windows shows it.
std::string Title(const std::string& code) {
  // Windows knows Kurdish only as Central Kurdish, which is Sorani.
  if (code.rfind("ku-", 0) == 0) return code.substr(3);
  wchar_t name[128] = {};
  const int size = GetLocaleInfoEx(
      std::wstring(code.begin(), code.end()).c_str(),
      LOCALE_SLOCALIZEDDISPLAYNAME, name, static_cast<int>(std::size(name)));
  return size > 1 ? Utf8(name) : code;
}

bool ReadAll(const std::filesystem::path& path, std::vector<uint8_t>* data) {
  std::ifstream file(path, std::ios::binary | std::ios::ate);
  if (!file) return false;
  const std::streamoff size = file.tellg();
  if (size <= 0) return false;
  data->resize(static_cast<size_t>(size));
  file.seekg(0);
  return static_cast<bool>(
      file.read(reinterpret_cast<char*>(data->data()), size));
}

std::string Sha256(std::vector<uint8_t>& data) {
  UCHAR hash[32];
  if (BCryptHash(BCRYPT_SHA256_ALG_HANDLE, nullptr, 0, data.data(),
                 static_cast<ULONG>(data.size()), hash, sizeof(hash)) != 0) {
    return std::string();
  }
  constexpr char kDigits[] = "0123456789abcdef";
  std::string out;
  for (const UCHAR byte : hash) {
    out += kDigits[byte >> 4];
    out += kDigits[byte & 15];
  }
  return out;
}

}  // namespace

SpeechPacks::SpeechPacks(std::filesystem::path assets,
                         std::filesystem::path folder)
    : assets_(std::move(assets)), folder_(std::move(folder)) {}

const std::vector<SpeechPacks::Pack>& SpeechPacks::Catalog() {
  std::call_once(read_, [this] {
    std::ifstream file(assets_ / L"packs.txt");
    std::string line;
    while (std::getline(file, line)) {
      std::istringstream fields(line);
      Pack pack;
      std::string languages;
      if (!(fields >> pack.name >> pack.bytes >> pack.raw >> pack.sha256 >>
            languages)) {
        continue;
      }
      std::istringstream codes(languages);
      for (std::string code; std::getline(codes, code, ',');) {
        pack.languages.push_back(code);
      }
      catalog_.push_back(std::move(pack));
    }
  });
  return catalog_;
}

std::filesystem::path SpeechPacks::File(const Pack& pack) const {
  return folder_ / (pack.sha256 + ".tzf");
}

bool SpeechPacks::Has(const Pack& pack) const {
  std::error_code error;
  const auto size = std::filesystem::file_size(File(pack), error);
  return !error && size == static_cast<uintmax_t>(pack.raw);
}

std::string SpeechPacks::Titles(const Pack& pack) {
  std::string out;
  for (const auto& code : pack.languages) {
    if (!out.empty()) out += ", ";
    out += Title(code);
  }
  return out;
}

std::map<std::string, std::string> SpeechPacks::Languages() {
  std::map<std::string, std::string> out;
  for (const char* code : kBundled) out[code] = Title(code);
  for (const auto& pack : Catalog()) {
    for (const auto& code : pack.languages) out[code] = Title(code);
  }
  return out;
}

std::vector<std::string> SpeechPacks::Ready() {
  std::vector<std::string> out(std::begin(kBundled), std::end(kBundled));
  for (const auto& pack : Catalog()) {
    if (Has(pack)) {
      out.insert(out.end(), pack.languages.begin(), pack.languages.end());
    }
  }
  return out;
}

std::vector<SpeechPackInfo> SpeechPacks::List() {
  std::vector<SpeechPackInfo> out;
  std::error_code error;
  const auto size = std::filesystem::file_size(assets_ / L"en-ru-uk.tzf", error);
  Pack builtin;
  builtin.languages.assign(std::begin(kBundled), std::end(kBundled));
  out.push_back({"en-ru-uk", Titles(builtin), builtin.languages, "", 0,
                 error ? 0 : static_cast<int64_t>(size), !error, true});
  const auto folder = Utf8(folder_.wstring());
  for (const auto& pack : Catalog()) {
    out.push_back({pack.name, Titles(pack), pack.languages, folder, pack.bytes,
                   pack.raw, Has(pack), false});
  }
  return out;
}

bool SpeechPacks::Delete(const std::string& name) {
  for (const auto& pack : Catalog()) {
    if (pack.name != name) continue;
    std::error_code error;
    std::filesystem::remove(File(pack), error);
    return !error;
  }
  return false;
}

std::string SpeechPacks::Candidates() {
  std::string out;
  const auto add = [&out](const std::string& code) {
    if (code == kManual) return;
    if (!out.empty()) out += ',';
    out += code;
  };
  for (const char* code : kBundled) add(code);
  for (const auto& pack : Catalog()) {
    for (const auto& code : pack.languages) add(code);
  }
  return out;
}

bool SpeechPacks::Weights(const std::string& code, bool unsure,
                          std::vector<uint8_t>* weights,
                          std::optional<MissingPack>* missing) {
  if (Bundled(code)) return Asset(L"en-ru-uk.tzf", weights);
  for (const auto& pack : Catalog()) {
    if (std::find(pack.languages.begin(), pack.languages.end(), code) ==
        pack.languages.end()) {
      continue;
    }
    if (Has(pack) && ReadAll(File(pack), weights) &&
        Sha256(*weights) == pack.sha256) {
      return true;
    }
    *missing = MissingPack{code,
                           Title(code),
                           pack.name,
                           Utf8(folder_.wstring()),
                           pack.bytes,
                           Titles(pack),
                           unsure};
    return false;
  }
  return false;
}

bool SpeechPacks::Asset(const wchar_t* name, std::vector<uint8_t>* data) const {
  return ReadAll(assets_ / name, data);
}

SpeechRecognizer::SpeechRecognizer(SpeechPacks* packs, std::string language,
                                   const std::atomic<bool>* stop)
    : packs_(packs), language_(std::move(language)), stop_(stop) {
  block_.reserve(kBlock);
  block_.assign(kPadding, 0.0f);
}

SpeechRecognizer::~SpeechRecognizer() {
  std::fill(block_.begin(), block_.end(), 0.0f);
  tinyasr_file_free(file_);
  tinyasr_free(model_);
}

bool SpeechRecognizer::Add(const int16_t* pcm, size_t count, uint32_t rate,
                           uint32_t channels) {
  return samples_.Add(pcm, count, rate, channels, &block_, kBlock,
                      [this] { return Flush(); });
}

bool SpeechRecognizer::Begin() {
  std::vector<uint8_t> vad;
  if (!packs_->Asset(L"silero_vad.onnx", &vad)) return false;
  std::string code = language_;
  float sure = 1;
  if (code.empty()) {
    // The first block doubles as the sample of the language.
    std::vector<uint8_t> weights;
    if (!packs_->Asset(L"tinylid.bin", &weights)) return false;
    TinylidModel* detector = tinylid_load(weights.data(), weights.size());
    if (!detector) return false;
    char found[32] = {};
    int32_t result = -1;
    if (tinylid_set_vad(detector, vad.data(), vad.size()) == 0) {
      result = tinylid_detect(detector, block_.data(), block_.size(),
                              packs_->Candidates().c_str(), found,
                              sizeof(found), &sure);
    }
    tinylid_free(detector);
    if (result < 0) return false;
    if (result == 0) return true;  // no speech so far
    code = found;
  }
  std::vector<uint8_t> weights;
  if (!packs_->Weights(code, sure < kSure, &weights, &missing_)) return false;
  char error[256];
  model_ = tinyasr_load(weights.data(), weights.size(), vad.data(), vad.size(),
                        error, sizeof(error));
  if (!model_) return false;
  tinyasr_set_threads(
      model_, std::clamp(std::thread::hardware_concurrency() / 2, 1u, 4u));
  file_ = tinyasr_file_new(model_, code.c_str(), 0, error, sizeof(error));
  return file_ != nullptr;
}

bool SpeechRecognizer::Flush() {
  if (*stop_) return false;
  if (block_.empty()) return true;
  if (!file_ && !Begin()) return false;
  if (file_) tinyasr_file_push(file_, block_.data(), block_.size());
  block_.clear();
  return Drain();
}

bool SpeechRecognizer::Drain() {
  while (file_) {
    if (*stop_) return false;
    const char* json = tinyasr_file_next(file_);
    if (!json) break;
    for (const auto& [word, joined] : SpeechWords(json)) {
      if (!text_.empty() && !joined) text_ += ' ';
      text_ += word;
    }
  }
  return true;
}

bool SpeechRecognizer::Finish(std::string* text) {
  if (!block_.empty()) {
    block_.resize(std::min(kBlock, block_.size() + kPadding), 0.0f);
  }
  if (!Flush()) return false;
  if (file_) {
    tinyasr_file_finish(file_);
    if (!Drain()) return false;
  }
  *text = std::move(text_);
  return true;
}

std::vector<std::pair<std::string, bool>> SpeechWords(const std::string& json) {
  // [{"text":"Hello,","start":0.52,"end":0.9,"join":true}, ...]
  constexpr char kText[] = "{\"text\":\"";
  std::vector<std::pair<std::string, bool>> out;
  size_t at = 0;
  while ((at = json.find(kText, at)) != std::string::npos) {
    at += sizeof(kText) - 1;
    std::string word;
    while (at < json.size() && json[at] != '"') {
      if (json[at] != '\\' || at + 1 >= json.size()) {
        word += json[at++];
        continue;
      }
      const char escaped = json[at + 1];
      at += 2;
      if (escaped == 'n') {
        word += '\n';
      } else if (escaped == 'u') {
        // Only control characters are written this way.
        word += ' ';
        at += 4;
      } else {
        word += escaped;
      }
    }
    const size_t end = std::min(json.find('}', at), json.size());
    out.emplace_back(std::move(word),
                     at < end && json.substr(at, end - at)
                                         .find("\"join\":true") !=
                                     std::string::npos);
    at = end;
  }
  return out;
}
