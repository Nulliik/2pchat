#include "media_channel.h"

#include <mfapi.h>
#include <mferror.h>
#include <mfidl.h>
#include <mfreadwrite.h>

#include <algorithm>
#include <cstdlib>
#include <variant>

#include "sealed_stream.h"

using flutter::EncodableMap;
using flutter::EncodableValue;
using Microsoft::WRL::ComPtr;

namespace {

constexpr UINT kDone = WM_APP + 41;
constexpr UINT_PTR kTimer = 1;
constexpr ULONGLONG kOpenLimit = 15000;
constexpr size_t kMaxLevels = 20 * 60 * 20;  // twenty minutes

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

// The loudness of each 50 ms of a sound.
bool ReadLevels(long long handle, std::vector<uint8_t>* levels,
                int64_t* millis) {
  ComPtr<IMFByteStream> stream;
  ComPtr<IMFSourceReader> reader;
  ComPtr<IMFMediaType> wanted;
  constexpr DWORD kAudio =
      static_cast<DWORD>(MF_SOURCE_READER_FIRST_AUDIO_STREAM);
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
  ComPtr<IMFMediaType> actual;
  if (FAILED(reader->SetCurrentMediaType(kAudio, nullptr, wanted.Get())) ||
      FAILED(reader->GetCurrentMediaType(kAudio, &actual))) {
    return false;
  }
  const UINT32 rate =
      MFGetAttributeUINT32(actual.Get(), MF_MT_AUDIO_SAMPLES_PER_SECOND, 0);
  const UINT32 channels =
      MFGetAttributeUINT32(actual.Get(), MF_MT_AUDIO_NUM_CHANNELS, 0);
  if (rate < 4000 || rate > 192000 || channels < 1 || channels > 8) {
    return false;
  }
  const size_t window = static_cast<size_t>(rate) * channels / 20;
  size_t counted = 0;
  int64_t total = 0;
  int peak = 0;
  while (levels->size() < kMaxLevels) {
    DWORD flags = 0;
    ComPtr<IMFSample> sample;
    if (FAILED(reader->ReadSample(kAudio, 0, nullptr, &flags, nullptr,
                                  &sample))) {
      return false;
    }
    if (flags & (MF_SOURCE_READERF_ENDOFSTREAM | MF_SOURCE_READERF_ERROR)) {
      break;
    }
    if (!sample) continue;
    ComPtr<IMFMediaBuffer> buffer;
    BYTE* data = nullptr;
    DWORD length = 0;
    if (FAILED(sample->ConvertToContiguousBuffer(&buffer)) ||
        FAILED(buffer->Lock(&data, nullptr, &length))) {
      return false;
    }
    const auto* pcm = reinterpret_cast<const int16_t*>(data);
    for (DWORD i = 0; i < length / 2; ++i) {
      peak = std::max(peak, std::abs(static_cast<int>(pcm[i])));
      ++total;
      if (++counted >= window) {
        levels->push_back(static_cast<uint8_t>(std::min(255, peak >> 7)));
        counted = 0;
        peak = 0;
      }
    }
    buffer->Unlock();
  }
  if (counted > 0) {
    levels->push_back(static_cast<uint8_t>(std::min(255, peak >> 7)));
  }
  *millis = total * 1000 / (static_cast<int64_t>(rate) * channels);
  return true;
}

}  // namespace

MediaChannel::MediaChannel(flutter::BinaryMessenger* messenger,
                           FlutterDesktopTextureRegistrarRef textures)
    : channel_(messenger, "2pchat/media",
               &flutter::StandardMethodCodec::GetInstance()),
      textures_(textures) {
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

void MediaChannel::Background(std::function<std::function<void()>()> work) {
  workers_.emplace_back([this, work = std::move(work)] {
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
  });
  // Threads that ended are joined when there are many.
  if (workers_.size() > 16) {
    workers_.front().join();
    workers_.erase(workers_.begin());
  }
}

void MediaChannel::Open(const EncodableValue* arguments,
                        std::unique_ptr<Result> result) {
  const auto* video = Find(arguments, "video");
  const auto* path_value = Find(arguments, "path");
  const auto* path =
      path_value ? std::get_if<std::string>(path_value) : nullptr;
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
