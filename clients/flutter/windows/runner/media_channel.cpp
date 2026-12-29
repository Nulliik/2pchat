#include "media_channel.h"

#include <mfapi.h>
#include <mferror.h>
#include <mfidl.h>
#include <mfreadwrite.h>

#include <algorithm>
#include <cstdlib>
#include <filesystem>
#include <optional>
#include <variant>

#include "sealed_stream.h"

using flutter::EncodableList;
using flutter::EncodableMap;
using flutter::EncodableValue;
using Microsoft::WRL::ComPtr;

namespace {

constexpr UINT kDone = WM_APP + 41;
constexpr UINT_PTR kTimer = 1;
constexpr ULONGLONG kOpenLimit = 15000;
constexpr size_t kMaxLevels = 20 * 60 * 20;  // twenty minutes
constexpr double kMaxSpeech = 605;           // seconds

const EncodableValue* Find(const EncodableValue* arguments, const char* key) {
  const auto* map =
      arguments ? std::get_if<EncodableMap>(arguments) : nullptr;
  if (!map) return nullptr;
  auto found = map->find(EncodableValue(key));
  return found == map->end() ? nullptr : &found->second;
}

int64_t Integer(const EncodableValue* arguments, const char* key) {
  const auto* value = Find(arguments, key);
  if (!value) return 0;
  if (const auto* narrow = std::get_if<int32_t>(value)) return *narrow;
  if (const auto* wide = std::get_if<int64_t>(value)) return *wide;
  return 0;
}

double Number(const EncodableValue* arguments, const char* key) {
  const auto* value = Find(arguments, key);
  if (value) {
    if (const auto* number = std::get_if<double>(value)) return *number;
  }
  return static_cast<double>(Integer(arguments, key));
}

const std::string* Text(const EncodableValue* arguments, const char* key) {
  const auto* value = Find(arguments, key);
  return value ? std::get_if<std::string>(value) : nullptr;
}

// The files of the application, next to the program.
std::filesystem::path SpeechAssets() {
  std::wstring path(32768, L'\0');
  path.resize(GetModuleFileNameW(nullptr, path.data(),
                                 static_cast<DWORD>(path.size())));
  return std::filesystem::path(path).parent_path() / L"data" / L"asr";
}

// All profiles share what was downloaded.
std::filesystem::path SpeechFolder() {
  std::wstring path(32768, L'\0');
  path.resize(GetEnvironmentVariableW(L"LOCALAPPDATA", path.data(),
                                      static_cast<DWORD>(path.size())));
  return std::filesystem::path(path) / L"2PChat" / L"Speech";
}

// Decodes a sound to 16-bit samples. Take gets them with their count, the rate
// and the number of channels, and returns false to stop. False if the sound
// cannot be read; complete says whether its end was reached.
template <typename Take>
bool DecodeSound(long long handle, bool* complete, Take take) {
  ComPtr<IMFByteStream> stream;
  ComPtr<IMFSourceReader> reader;
  ComPtr<IMFMediaType> wanted;
  constexpr DWORD kAudio =
      static_cast<DWORD>(MF_SOURCE_READER_FIRST_AUDIO_STREAM);
  *complete = false;
  if (!OpenMediaStream(handle, std::wstring(), &stream) ||
      FAILED(MFCreateSourceReaderFromByteStream(stream.Get(), nullptr,
                                                &reader)) ||
      FAILED(MFCreateMediaType(&wanted)) ||
      FAILED(wanted->SetGUID(MF_MT_MAJOR_TYPE, MFMediaType_Audio)) ||
      FAILED(wanted->SetGUID(MF_MT_SUBTYPE, MFAudioFormat_PCM)) ||
      FAILED(wanted->SetUINT32(MF_MT_AUDIO_BITS_PER_SAMPLE, 16))) {
    return false;
  }
  reader->SetStreamSelection(
      static_cast<DWORD>(MF_SOURCE_READER_ALL_STREAMS), FALSE);
  reader->SetStreamSelection(kAudio, TRUE);
  if (FAILED(reader->SetCurrentMediaType(kAudio, nullptr, wanted.Get()))) {
    return false;
  }
  UINT32 rate = 0;
  UINT32 channels = 0;
  const auto read_format = [&] {
    ComPtr<IMFMediaType> actual;
    if (FAILED(reader->GetCurrentMediaType(kAudio, &actual))) return false;
    rate =
        MFGetAttributeUINT32(actual.Get(), MF_MT_AUDIO_SAMPLES_PER_SECOND, 0);
    channels = MFGetAttributeUINT32(actual.Get(), MF_MT_AUDIO_NUM_CHANNELS, 0);
    return rate >= 4000 && rate <= 192000 && channels >= 1 && channels <= 8;
  };
  if (!read_format()) return false;
  while (true) {
    DWORD flags = 0;
    ComPtr<IMFSample> sample;
    if (FAILED(reader->ReadSample(kAudio, 0, nullptr, &flags, nullptr,
                                  &sample))) {
      return false;
    }
    if (flags & MF_SOURCE_READERF_ERROR) return true;
    if ((flags & MF_SOURCE_READERF_CURRENTMEDIATYPECHANGED) && !read_format()) {
      return false;
    }
    if (sample) {
      ComPtr<IMFMediaBuffer> buffer;
      BYTE* data = nullptr;
      DWORD length = 0;
      if (FAILED(sample->ConvertToContiguousBuffer(&buffer)) ||
          FAILED(buffer->Lock(&data, nullptr, &length))) {
        return false;
      }
      const bool more = take(reinterpret_cast<const int16_t*>(data),
                             static_cast<size_t>(length / 2), rate, channels);
      buffer->Unlock();
      if (!more) return true;
    }
    if (flags & MF_SOURCE_READERF_ENDOFSTREAM) {
      *complete = true;
      return true;
    }
  }
}

// The loudness of each 50 ms of a sound.
bool ReadLevels(long long handle, std::vector<uint8_t>* levels,
                int64_t* millis) {
  size_t counted = 0;
  int64_t total = 0;
  int64_t per_second = 1;
  int peak = 0;
  bool complete = false;
  const bool ok = DecodeSound(
      handle, &complete,
      [&](const int16_t* pcm, size_t count, UINT32 rate, UINT32 channels) {
        per_second = static_cast<int64_t>(rate) * channels;
        const size_t window = static_cast<size_t>(per_second / 20);
        for (size_t i = 0; i < count; ++i) {
          peak = std::max(peak, std::abs(static_cast<int>(pcm[i])));
          ++total;
          if (++counted >= window) {
            levels->push_back(static_cast<uint8_t>(std::min(255, peak >> 7)));
            counted = 0;
            peak = 0;
          }
        }
        return levels->size() < kMaxLevels;
      });
  if (!ok) return false;
  if (counted > 0) {
    levels->push_back(static_cast<uint8_t>(std::min(255, peak >> 7)));
  }
  *millis = total * 1000 / per_second;
  return true;
}

}  // namespace

MediaChannel::MediaChannel(flutter::BinaryMessenger* messenger,
                           FlutterDesktopTextureRegistrarRef textures)
    : channel_(messenger, "2pchat/media",
               &flutter::StandardMethodCodec::GetInstance()),
      textures_(textures),
      packs_(SpeechAssets(), SpeechFolder()) {
  WNDCLASSW window_class = {};
  window_class.lpfnWndProc = WindowProc;
  window_class.hInstance = GetModuleHandleW(nullptr);
  window_class.lpszClassName = L"2PChatMedia";
  RegisterClassW(&window_class);
  window_ = CreateWindowW(window_class.lpszClassName, L"", 0, 0, 0, 0, 0,
                          HWND_MESSAGE, nullptr, window_class.hInstance,
                          nullptr);
  SetWindowLongPtrW(window_, GWLP_USERDATA, reinterpret_cast<LONG_PTR>(this));
  channel_.SetMethodCallHandler([this](const auto& call, auto result) {
    Handle(call, std::move(result));
  });
}

MediaChannel::~MediaChannel() {
  channel_.SetMethodCallHandler(nullptr);
  SetWindowLongPtrW(window_, GWLP_USERDATA, 0);
  {
    std::lock_guard<std::mutex> lock(mutex_);
    closing_ = true;
  }
  wake_.notify_all();
  if (recognition_.joinable()) recognition_.join();
  for (auto& worker : workers_) {
    if (worker.joinable()) worker.join();
  }
  DestroyWindow(window_);
}

LRESULT CALLBACK MediaChannel::WindowProc(HWND window, UINT message,
                                          WPARAM wparam, LPARAM lparam) {
  auto* self = reinterpret_cast<MediaChannel*>(
      GetWindowLongPtrW(window, GWLP_USERDATA));
  if (self && message == kDone) {
    std::vector<std::function<void()>> ready;
    {
      std::lock_guard<std::mutex> lock(self->mutex_);
      ready.swap(self->done_);
    }
    for (auto& run : ready) run();
    return 0;
  }
  if (self && message == WM_TIMER && wparam == kTimer) {
    self->Tick();
    return 0;
  }
  return DefWindowProcW(window, message, wparam, lparam);
}

void MediaChannel::Run(const std::function<std::function<void()>()>& work) {
  const HRESULT com = CoInitializeEx(nullptr, COINIT_MULTITHREADED);
  const bool started = SUCCEEDED(MFStartup(MF_VERSION, MFSTARTUP_LITE));
  auto run = work();
  if (started) MFShutdown();
  if (SUCCEEDED(com)) CoUninitialize();
  {
    std::lock_guard<std::mutex> lock(mutex_);
    done_.push_back(std::move(run));
  }
  PostMessageW(window_, kDone, 0, 0);
}

void MediaChannel::Recognize(std::function<std::function<void()>()> work) {
  {
    std::lock_guard<std::mutex> lock(mutex_);
    waiting_.push_back(std::move(work));
  }
  wake_.notify_one();
  if (recognition_.joinable()) return;
  recognition_ = std::thread([this] {
    while (true) {
      std::function<std::function<void()>()> next;
      {
        std::unique_lock<std::mutex> lock(mutex_);
        wake_.wait(lock, [this] { return closing_ || !waiting_.empty(); });
        if (closing_) return;
        next = std::move(waiting_.front());
        waiting_.pop_front();
      }
      Run(next);
    }
  });
}

void MediaChannel::Transcribe(const EncodableValue* arguments,
                              std::unique_ptr<Result> result) {
  const int64_t handle = Integer(arguments, "handle");
  const std::string* chosen = Text(arguments, "language");
  const std::string language = chosen ? *chosen : std::string();
  std::shared_ptr<Result> reply = std::move(result);
  Recognize([this, handle, language, reply]() -> std::function<void()> {
    SpeechRecognizer recognizer(&packs_, language, &closing_);
    std::string text;
    double seconds = 0;
    bool complete = false;
    const bool ok =
        DecodeSound(handle, &complete,
                    [&](const int16_t* pcm, size_t count, UINT32 rate,
                        UINT32 channels) {
                      seconds += static_cast<double>(count) / rate / channels;
                      return seconds <= kMaxSpeech &&
                             recognizer.Add(pcm, count, rate, channels);
                    }) &&
        complete && recognizer.Finish(&text);
    const std::optional<MissingPack> missing = recognizer.missing();
    return [=] {
      if (ok) {
        reply->Success(EncodableValue(text));
      } else if (missing) {
        reply->Error(
            "asrPack", "Missing language pack",
            EncodableValue(EncodableMap{
                {EncodableValue("code"), EncodableValue(missing->code)},
                {EncodableValue("title"), EncodableValue(missing->title)},
                {EncodableValue("name"), EncodableValue(missing->name)},
                {EncodableValue("path"), EncodableValue(missing->folder)},
                {EncodableValue("bytes"), EncodableValue(missing->bytes)},
                {EncodableValue("languages"),
                 EncodableValue(missing->languages)},
                {EncodableValue("unsure"), EncodableValue(missing->unsure)},
            }));
      } else {
        reply->Error("asr", "Transcription failed");
      }
    };
  });
}

void MediaChannel::Background(std::function<std::function<void()>()> work) {
  workers_.emplace_back([this, work = std::move(work)] { Run(work); });
  // Threads that ended are joined when there are many.
  if (workers_.size() > 16) {
    workers_.front().join();
    workers_.erase(workers_.begin());
  }
}

void MediaChannel::Open(const EncodableValue* arguments,
                        std::unique_ptr<Result> result) {
  const auto* video = Find(arguments, "video");
  const std::string* path = Text(arguments, "path");
  auto player = std::make_unique<MediaPlayer>(
      textures_, video && std::get_if<bool>(video) && std::get<bool>(*video));
  if (!player->Open(Integer(arguments, "handle"),
                    path ? WideText(*path) : std::wstring())) {
    result->Error("media", "The file cannot be played");
    return;
  }
  const int id = ++last_;
  players_[id] = std::move(player);
  opening_.push_back({id, std::move(result), GetTickCount64()});
  SetTimer(window_, kTimer, 20, nullptr);
}

void MediaChannel::Tick() {
  for (size_t i = 0; i < opening_.size();) {
    auto& waiting = opening_[i];
    auto found = players_.find(waiting.id);
    if (found == players_.end()) {
      waiting.result->Error("media", "Closed");
    } else if (found->second->phase() == MediaPlayer::Phase::kReady) {
      MediaPlayer& player = *found->second;
      player.Begin();
      EncodableMap reply = {
          {EncodableValue("id"), EncodableValue(waiting.id)},
          {EncodableValue("duration"),
           EncodableValue(static_cast<int32_t>(player.Duration() * 1000))},
          {EncodableValue("width"),
           EncodableValue(static_cast<int32_t>(player.width()))},
          {EncodableValue("height"),
           EncodableValue(static_cast<int32_t>(player.height()))},
      };
      if (player.texture() >= 0) {
        reply[EncodableValue("texture")] = EncodableValue(player.texture());
      }
      waiting.result->Success(EncodableValue(reply));
    } else if (found->second->phase() == MediaPlayer::Phase::kFailed ||
               GetTickCount64() - waiting.since > kOpenLimit) {
      players_.erase(found);
      waiting.result->Error("media", "The file cannot be played");
    } else {
      ++i;
      continue;
    }
    opening_.erase(opening_.begin() + i);
  }
  if (opening_.empty()) KillTimer(window_, kTimer);
}

void MediaChannel::Handle(
    const flutter::MethodCall<EncodableValue>& call,
    std::unique_ptr<Result> result) {
  const auto* arguments = call.arguments();
  const std::string& method = call.method_name();
  auto found = players_.find(static_cast<int>(Integer(arguments, "id")));
  MediaPlayer* player =
      found == players_.end() ? nullptr : found->second.get();
  if (method == "open") {
    Open(arguments, std::move(result));
    return;
  }
  if (method == "transcribe") {
    Transcribe(arguments, std::move(result));
    return;
  }
  if (method == "speechLanguages" || method == "speechReady" ||
      method == "speechPacks" || method == "speechDelete") {
    const std::string* text = Text(arguments, "name");
    const std::string name = text ? *text : std::string();
    std::shared_ptr<Result> reply = std::move(result);
    Background([this, method, name, reply]() -> std::function<void()> {
      EncodableValue value;
      bool ok = true;
      if (method == "speechLanguages") {
        EncodableMap languages;
        for (const auto& [code, title] : packs_.Languages()) {
          languages[EncodableValue(code)] = EncodableValue(title);
        }
        value = languages;
      } else if (method == "speechReady") {
        EncodableList codes;
        for (const auto& code : packs_.Ready()) codes.emplace_back(code);
        value = codes;
      } else if (method == "speechPacks") {
        EncodableList packs;
        for (const auto& pack : packs_.List()) {
          EncodableList codes;
          for (const auto& code : pack.codes) {
            codes.emplace_back(code.substr(0, code.find('-')));
          }
          packs.emplace_back(EncodableMap{
              {EncodableValue("name"), EncodableValue(pack.name)},
              {EncodableValue("languages"), EncodableValue(pack.languages)},
              {EncodableValue("bytes"), EncodableValue(pack.bytes)},
              {EncodableValue("raw"), EncodableValue(pack.raw)},
              {EncodableValue("path"), EncodableValue(pack.folder)},
              {EncodableValue("codes"), EncodableValue(codes)},
              {EncodableValue("installed"), EncodableValue(pack.installed)},
              {EncodableValue("bundled"), EncodableValue(pack.bundled)},
          });
        }
        value = packs;
      } else {
        ok = packs_.Delete(name);
      }
      return [=] {
        if (ok) {
          reply->Success(value);
        } else {
          reply->Error("media", "The pack cannot be removed");
        }
      };
    });
    return;
  }
  if (method == "levels") {
    const int64_t handle = Integer(arguments, "handle");
    std::shared_ptr<Result> reply = std::move(result);
    Background([handle, reply]() -> std::function<void()> {
      auto levels = std::make_shared<std::vector<uint8_t>>();
      int64_t millis = 0;
      const bool ok = ReadLevels(handle, levels.get(), &millis);
      return [=] {
        if (!ok) {
          reply->Error("media", "The sound cannot be read");
          return;
        }
        reply->Success(EncodableValue(EncodableMap{
            {EncodableValue("levels"), EncodableValue(*levels)},
            {EncodableValue("millis"), EncodableValue(millis)},
        }));
      };
    });
    return;
  }
  if (method == "recordStop") {
    std::shared_ptr<VoiceRecorder> recorder = std::move(recorder_);
    std::shared_ptr<Result> reply = std::move(result);
    if (!recorder) {
      reply->Success();
      return;
    }
    Background([recorder, reply]() -> std::function<void()> {
      auto voice = std::make_shared<VoiceRecording>();
      const bool ok = recorder->Stop(voice.get());
      return [=] {
        if (!ok) {
          reply->Success();
          return;
        }
        reply->Success(EncodableValue(EncodableMap{
            {EncodableValue("config"), EncodableValue(voice->config)},
            {EncodableValue("data"), EncodableValue(voice->data)},
            {EncodableValue("sizes"), EncodableValue(voice->sizes)},
            {EncodableValue("levels"), EncodableValue(voice->levels)},
            {EncodableValue("millis"), EncodableValue(voice->millis)},
            {EncodableValue("rate"), EncodableValue(VoiceRecorder::kRate)},
        }));
      };
    });
    return;
  }
  EncodableValue reply;
  if (method == "state") {
    if (player) {
      reply = EncodableMap{
          {EncodableValue("position"),
           EncodableValue(static_cast<int32_t>(player->Position() * 1000))},
          {EncodableValue("playing"), EncodableValue(player->Playing())},
          {EncodableValue("ended"), EncodableValue(player->ended())},
          {EncodableValue("failed"),
           EncodableValue(player->phase() == MediaPlayer::Phase::kFailed)},
      };
    }
  } else if (method == "play") {
    if (player) player->Play();
  } else if (method == "pause") {
    if (player) player->Pause();
  } else if (method == "seek") {
    if (player) player->Seek(Number(arguments, "at") / 1000);
  } else if (method == "speed") {
    if (player) player->SetSpeed(Number(arguments, "speed"));
  } else if (method == "volume") {
    if (player) player->SetVolume(Number(arguments, "volume"));
  } else if (method == "close") {
    if (player) players_.erase(found);
  } else if (method == "microphone") {
    reply = true;  // Windows answers when recording starts.
  } else if (method == "recordStart") {
    recorder_ = std::make_unique<VoiceRecorder>();
    if (!recorder_->Start()) {
      recorder_.reset();
      result->Error("media", "The microphone is not available");
      return;
    }
  } else if (method == "recordState") {
    if (recorder_) {
      reply = EncodableMap{
          {EncodableValue("millis"), EncodableValue(recorder_->millis())},
          {EncodableValue("level"), EncodableValue(recorder_->level())},
          {EncodableValue("failed"), EncodableValue(recorder_->failed())},
      };
    }
  } else if (method == "recordCancel") {
    recorder_.reset();
  } else {
    result->NotImplemented();
    return;
  }
  result->Success(reply);
}
