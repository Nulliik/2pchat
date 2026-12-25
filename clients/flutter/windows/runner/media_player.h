#ifndef RUNNER_MEDIA_PLAYER_H_
#define RUNNER_MEDIA_PLAYER_H_

#include <windows.h>

#include <mfmediaengine.h>
#include <wincodec.h>
#include <wrl/client.h>

#include <flutter_texture_registrar.h>

#include <atomic>
#include <memory>
#include <mutex>
#include <string>
#include <thread>
#include <vector>

// Plays one sound or video. Video is shown through a Flutter texture.
class MediaPlayer {
 public:
  enum class Phase { kOpening, kReady, kFailed };

  MediaPlayer(FlutterDesktopTextureRegistrarRef textures, bool video);
  ~MediaPlayer();

  bool Open(long long handle, const std::wstring& path);
  Phase phase() const { return notify_->phase; }
  bool ended() const { return notify_->ended; }
  int64_t texture() const { return texture_ ? texture_->id : -1; }
  DWORD width() const { return width_; }
  DWORD height() const { return height_; }
  double Duration() const;
  double Position() const;
  bool Playing() const;
  void Play();
  void Pause();
  void Seek(double seconds);
  void SetSpeed(double speed);
  void SetVolume(double volume);

  // Called once, when the file is ready: begins to show frames.
  void Begin();

 private:
  // Lives until Flutter has let go of it.
  struct Frame {
    std::mutex mutex;
    std::vector<uint8_t> shown;
    FlutterDesktopPixelBuffer buffer = {};
    int64_t id = -1;
  };

  // Outlives the player: the engine reports from its own threads.
  struct State {
    std::atomic<Phase> phase{Phase::kOpening};
    std::atomic<bool> ended{false};
  };

  void ShowFrames();

  FlutterDesktopTextureRegistrarRef textures_;
  const bool video_;
  bool started_ = false;
  std::shared_ptr<State> notify_;
  std::shared_ptr<Frame> texture_;
  Microsoft::WRL::ComPtr<IMFMediaEngineEx> engine_;
  DWORD width_ = 0;
  DWORD height_ = 0;
  std::atomic<bool> running_{false};
  std::thread worker_;
  friend class EngineNotify;
};

#endif  // RUNNER_MEDIA_PLAYER_H_
