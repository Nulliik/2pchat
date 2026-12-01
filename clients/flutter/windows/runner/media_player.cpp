#include "media_player.h"

#include <mfapi.h>
#include <wrl/implements.h>

#include <algorithm>
#include <cmath>

#include "sealed_stream.h"

using Microsoft::WRL::ClassicCom;
using Microsoft::WRL::ComPtr;
using Microsoft::WRL::RuntimeClass;
using Microsoft::WRL::RuntimeClassFlags;

// Frames are converted without the graphics card, so their size is limited.
constexpr DWORD kMaxSide = 1280;

class EngineNotify
    : public RuntimeClass<RuntimeClassFlags<ClassicCom>, IMFMediaEngineNotify> {
 public:
  explicit EngineNotify(std::shared_ptr<MediaPlayer::State> state)
      : state_(std::move(state)) {}

  IFACEMETHODIMP EventNotify(DWORD event, DWORD_PTR, DWORD) override {
    switch (event) {
      case MF_MEDIA_ENGINE_EVENT_LOADEDDATA:
        if (state_->phase == MediaPlayer::Phase::kOpening) {
          state_->phase = MediaPlayer::Phase::kReady;
        }
        break;
      case MF_MEDIA_ENGINE_EVENT_ERROR:
        state_->phase = MediaPlayer::Phase::kFailed;
        break;
      case MF_MEDIA_ENGINE_EVENT_ENDED:
        state_->ended = true;
        break;
      case MF_MEDIA_ENGINE_EVENT_PLAY:
      case MF_MEDIA_ENGINE_EVENT_SEEKING:
        state_->ended = false;
        break;
    }
    return S_OK;
  }

 private:
  std::shared_ptr<MediaPlayer::State> state_;
};

MediaPlayer::MediaPlayer(FlutterDesktopTextureRegistrarRef textures, bool video)
    : textures_(textures), video_(video), notify_(std::make_shared<State>()) {}

MediaPlayer::~MediaPlayer() {
  running_ = false;
  if (worker_.joinable()) worker_.join();
  if (engine_) engine_->Shutdown();
  engine_.Reset();
  if (texture_) {
    auto* kept = new std::shared_ptr<Frame>(texture_);
    FlutterDesktopTextureRegistrarUnregisterExternalTexture(
        textures_, texture_->id,
        [](void* data) { delete static_cast<std::shared_ptr<Frame>*>(data); },
        kept);
  }
  if (started_) MFShutdown();
}

bool MediaPlayer::Open(long long handle, const std::wstring& path) {
  if (FAILED(MFStartup(MF_VERSION))) return false;
  started_ = true;
  ComPtr<IMFMediaEngineClassFactory> factory;
  ComPtr<IMFAttributes> attributes;
  ComPtr<IMFMediaEngine> engine;
  ComPtr<IMFByteStream> stream;
  auto notify = Microsoft::WRL::Make<EngineNotify>(notify_);
  if (!notify || !OpenMediaStream(handle, path, &stream) ||
      FAILED(CoCreateInstance(CLSID_MFMediaEngineClassFactory, nullptr,
                              CLSCTX_INPROC_SERVER, IID_PPV_ARGS(&factory))) ||
      FAILED(MFCreateAttributes(&attributes, 2)) ||
      FAILED(attributes->SetUnknown(MF_MEDIA_ENGINE_CALLBACK, notify.Get())) ||
      FAILED(attributes->SetUINT32(MF_MEDIA_ENGINE_VIDEO_OUTPUT_FORMAT,
                                   DXGI_FORMAT_B8G8R8A8_UNORM)) ||
      FAILED(factory->CreateInstance(video_ ? 0 : MF_MEDIA_ENGINE_AUDIOONLY,
                                     attributes.Get(), &engine)) ||
      FAILED(engine.As(&engine_))) {
    return false;
  }
  engine_->SetPreload(MF_MEDIA_ENGINE_PRELOAD_AUTOMATIC);
  // Only a hint of the format; nothing is fetched from it.
  BSTR name = SysAllocString(video_ ? L"video.mp4" : L"sound.m4a");
  const HRESULT result = engine_->SetSourceFromByteStream(stream.Get(), name);
  SysFreeString(name);
  // Setting the source loads it.
  return SUCCEEDED(result);
}

void MediaPlayer::Begin() {
  if (!video_ || texture_) return;
  DWORD width = 0, height = 0;
  if (FAILED(engine_->GetNativeVideoSize(&width, &height)) || width == 0 ||
      height == 0) {
    return;
  }
  const double scale =
      std::min(1.0, static_cast<double>(kMaxSide) / std::max(width, height));
  width_ = std::max<DWORD>(2, static_cast<DWORD>(width * scale));
  height_ = std::max<DWORD>(2, static_cast<DWORD>(height * scale));
  texture_ = std::make_shared<Frame>();
  texture_->shown.assign(static_cast<size_t>(width_) * height_ * 4, 0);
  FlutterDesktopTextureInfo info = {};
  info.type = kFlutterDesktopPixelBufferTexture;
  info.pixel_buffer_config.user_data = texture_.get();
  const DWORD shown_width = width_, shown_height = height_;
  texture_->buffer.width = shown_width;
  texture_->buffer.height = shown_height;
  info.pixel_buffer_config.callback =
      [](size_t, size_t, void* data) -> const FlutterDesktopPixelBuffer* {
    auto* frame = static_cast<Frame*>(data);
    frame->mutex.lock();
    frame->buffer.buffer = frame->shown.data();
    frame->buffer.release_context = frame;
    frame->buffer.release_callback = [](void* context) {
      static_cast<Frame*>(context)->mutex.unlock();
    };
    return &frame->buffer;
  };
  texture_->id =
      FlutterDesktopTextureRegistrarRegisterExternalTexture(textures_, &info);
  running_ = true;
  worker_ = std::thread([this] { ShowFrames(); });
}

void MediaPlayer::ShowFrames() {
  const HRESULT com = CoInitializeEx(nullptr, COINIT_MULTITHREADED);
  {
    ComPtr<IWICImagingFactory> factory;
    ComPtr<IWICBitmap> bitmap;
    const bool ok =
        SUCCEEDED(CoCreateInstance(CLSID_WICImagingFactory, nullptr,
                                   CLSCTX_INPROC_SERVER,
                                   IID_PPV_ARGS(&factory))) &&
        SUCCEEDED(factory->CreateBitmap(width_, height_,
                                        GUID_WICPixelFormat32bppBGRA,
                                        WICBitmapCacheOnDemand, &bitmap));
    std::vector<uint8_t> row(static_cast<size_t>(width_) * height_ * 4);
    while (ok && running_) {
      LONGLONG time = 0;
      if (engine_->OnVideoStreamTick(&time) != S_OK) {
        Sleep(8);
        continue;
      }
      const MFVideoNormalizedRect source = {0, 0, 1, 1};
      const RECT target = {0, 0, static_cast<LONG>(width_),
                           static_cast<LONG>(height_)};
      const MFARGB border = {0, 0, 0, 255};
      if (FAILED(engine_->TransferVideoFrame(bitmap.Get(), &source, &target,
                                             &border)) ||
          FAILED(bitmap->CopyPixels(nullptr, width_ * 4,
                                    static_cast<UINT>(row.size()),
                                    row.data()))) {
        Sleep(8);
        continue;
      }
      for (size_t i = 0; i < row.size(); i += 4) {
        std::swap(row[i], row[i + 2]);
        row[i + 3] = 255;
      }
      {
        std::lock_guard<std::mutex> lock(texture_->mutex);
        texture_->shown.swap(row);
      }
      FlutterDesktopTextureRegistrarMarkExternalTextureFrameAvailable(
          textures_, texture_->id);
    }
  }
  if (SUCCEEDED(com)) CoUninitialize();
}

double MediaPlayer::Duration() const {
  const double seconds = engine_ ? engine_->GetDuration() : 0;
  return std::isfinite(seconds) && seconds > 0 ? seconds : 0;
}

double MediaPlayer::Position() const {
  return engine_ ? engine_->GetCurrentTime() : 0;
}

bool MediaPlayer::Playing() const {
  return engine_ && !engine_->IsPaused() && !engine_->IsEnded();
}

void MediaPlayer::Play() {
  notify_->ended = false;
  if (engine_) engine_->Play();
}

void MediaPlayer::Pause() {
  if (engine_) engine_->Pause();
}

void MediaPlayer::Seek(double seconds) {
  notify_->ended = false;
  if (engine_) engine_->SetCurrentTime(seconds);
}

void MediaPlayer::SetSpeed(double speed) {
  if (!engine_) return;
  engine_->SetDefaultPlaybackRate(speed);
  engine_->SetPlaybackRate(speed);
}

void MediaPlayer::SetVolume(double volume) {
  if (engine_) engine_->SetVolume(volume);
}
