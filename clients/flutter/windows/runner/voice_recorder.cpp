#include "voice_recorder.h"

#include <audioclient.h>
#include <mfapi.h>
#include <mferror.h>
#include <mfidl.h>
#include <mftransform.h>
#include <mmdeviceapi.h>
#include <wmcodecdsp.h>
#include <wrl/client.h>

#include <algorithm>
#include <cstdlib>

using Microsoft::WRL::ComPtr;

namespace {

constexpr int64_t kMaxSamples = 10LL * 60 * VoiceRecorder::kRate;
constexpr int kWindow = VoiceRecorder::kRate / 20;
constexpr UINT32 kBytesPerSecond = 12000;  // the least the encoder offers

void Clear(std::vector<int16_t>* samples) {
  if (!samples->empty()) {
    SecureZeroMemory(samples->data(), samples->size() * sizeof(int16_t));
  }
  samples->clear();
}

}  // namespace

VoiceRecorder::VoiceRecorder() = default;

VoiceRecorder::~VoiceRecorder() {
  running_ = false;
  if (worker_.joinable()) worker_.join();
  Clear(&samples_);
}

bool VoiceRecorder::Start() {
  HANDLE ready = CreateEventW(nullptr, TRUE, FALSE, nullptr);
  if (!ready) return false;
  running_ = true;
  worker_ = std::thread([this, ready] { Record(ready); });
  WaitForSingleObject(ready, 5000);
  const bool ok = started_;
  if (!ok) {
    running_ = false;
    worker_.join();
  }
  CloseHandle(ready);
  return ok;
}

int64_t VoiceRecorder::millis() const { return count_ * 1000 / kRate; }

void VoiceRecorder::Record(HANDLE ready) {
  const HRESULT com = CoInitializeEx(nullptr, COINIT_MULTITHREADED);
  {
    ComPtr<IMMDeviceEnumerator> devices;
    ComPtr<IMMDevice> device;
    ComPtr<IAudioClient> client;
    ComPtr<IAudioCaptureClient> capture;
    WAVEFORMATEX format = {};
    format.wFormatTag = WAVE_FORMAT_PCM;
    format.nChannels = 1;
    format.nSamplesPerSec = kRate;
    format.wBitsPerSample = 16;
    format.nBlockAlign = 2;
    format.nAvgBytesPerSec = kRate * 2;
    const bool opened =
        SUCCEEDED(CoCreateInstance(__uuidof(MMDeviceEnumerator), nullptr,
                                   CLSCTX_ALL, IID_PPV_ARGS(&devices))) &&
        SUCCEEDED(devices->GetDefaultAudioEndpoint(eCapture, eConsole,
                                                   &device)) &&
        SUCCEEDED(device->Activate(__uuidof(IAudioClient), CLSCTX_ALL, nullptr,
                                   &client)) &&
        SUCCEEDED(client->Initialize(
            AUDCLNT_SHAREMODE_SHARED,
            AUDCLNT_STREAMFLAGS_AUTOCONVERTPCM |
                AUDCLNT_STREAMFLAGS_SRC_DEFAULT_QUALITY,
            10000000, 0, &format, nullptr)) &&
        SUCCEEDED(client->GetService(IID_PPV_ARGS(&capture))) &&
        SUCCEEDED(client->Start());
    started_ = opened;
    SetEvent(ready);
    while (opened && running_) {
      UINT32 waiting = 0;
      if (FAILED(capture->GetNextPacketSize(&waiting))) {
        failed_ = true;
        break;
      }
      if (waiting == 0) {
        Sleep(15);
        continue;
      }
      BYTE* data = nullptr;
      UINT32 frames = 0;
      DWORD flags = 0;
      if (FAILED(capture->GetBuffer(&data, &frames, &flags, nullptr, nullptr))) {
        failed_ = true;
        break;
      }
      int peak = 0;
      const auto* pcm = reinterpret_cast<const int16_t*>(data);
      for (UINT32 i = 0; i < frames; ++i) {
        const int16_t value =
            (flags & AUDCLNT_BUFFERFLAGS_SILENT) ? int16_t{0} : pcm[i];
        samples_.push_back(value);
        peak = std::max(peak, std::abs(static_cast<int>(value)));
      }
      capture->ReleaseBuffer(frames);
      level_ = std::min(255, peak >> 7);
      count_ = static_cast<int64_t>(samples_.size());
      if (count_ >= kMaxSamples) break;
    }
    if (client) client->Stop();
  }
  if (SUCCEEDED(com)) CoUninitialize();
}

bool VoiceRecorder::Stop(VoiceRecording* out) {
  running_ = false;
  if (worker_.joinable()) worker_.join();
  bool ok = false;
  // The encoder may not live in the thread of the window.
  std::thread encoder([&] {
    const HRESULT com = CoInitializeEx(nullptr, COINIT_MULTITHREADED);
    if (SUCCEEDED(MFStartup(MF_VERSION, MFSTARTUP_LITE))) {
      ok = !samples_.empty() && Encode(out);
      MFShutdown();
    }
    if (SUCCEEDED(com)) CoUninitialize();
  });
  encoder.join();
  for (size_t at = 0; at < samples_.size(); at += kWindow) {
    int peak = 0;
    const size_t end = std::min(samples_.size(), at + kWindow);
    for (size_t i = at; i < end; ++i) {
      peak = std::max(peak, std::abs(static_cast<int>(samples_[i])));
    }
    out->levels.push_back(static_cast<uint8_t>(std::min(255, peak >> 7)));
  }
  out->millis = millis();
  Clear(&samples_);
  return ok;
}

bool VoiceRecorder::Encode(VoiceRecording* out) {
  ComPtr<IMFTransform> encoder;
  ComPtr<IMFMediaType> input, output;
  if (FAILED(CoCreateInstance(CLSID_AACMFTEncoder, nullptr, CLSCTX_INPROC_SERVER,
                              IID_PPV_ARGS(&encoder))) ||
      FAILED(MFCreateMediaType(&input)) || FAILED(MFCreateMediaType(&output))) {
    return false;
  }
  for (IMFMediaType* type : {input.Get(), output.Get()}) {
    type->SetGUID(MF_MT_MAJOR_TYPE, MFMediaType_Audio);
    type->SetUINT32(MF_MT_AUDIO_BITS_PER_SAMPLE, 16);
    type->SetUINT32(MF_MT_AUDIO_SAMPLES_PER_SECOND, kRate);
    type->SetUINT32(MF_MT_AUDIO_NUM_CHANNELS, 1);
  }
  input->SetGUID(MF_MT_SUBTYPE, MFAudioFormat_PCM);
  input->SetUINT32(MF_MT_AUDIO_BLOCK_ALIGNMENT, 2);
  input->SetUINT32(MF_MT_AUDIO_AVG_BYTES_PER_SECOND, kRate * 2);
  output->SetGUID(MF_MT_SUBTYPE, MFAudioFormat_AAC);
  output->SetUINT32(MF_MT_AUDIO_AVG_BYTES_PER_SECOND, kBytesPerSecond);
  output->SetUINT32(MF_MT_AAC_PAYLOAD_TYPE, 0);
  if (FAILED(encoder->SetInputType(0, input.Get(), 0)) ||
      FAILED(encoder->SetOutputType(0, output.Get(), 0))) {
    return false;
  }
  // The description follows twelve bytes of HEAACWAVEINFO.
  ComPtr<IMFMediaType> current;
  UINT8* description = nullptr;
  UINT32 length = 0;
  if (FAILED(encoder->GetOutputCurrentType(0, &current)) ||
      FAILED(current->GetAllocatedBlob(MF_MT_USER_DATA, &description,
                                       &length))) {
    return false;
  }
  if (length > 12) out->config.assign(description + 12, description + length);
  CoTaskMemFree(description);
  if (out->config.empty()) return false;

  MFT_OUTPUT_STREAM_INFO info = {};
  if (FAILED(encoder->GetOutputStreamInfo(0, &info))) return false;
  encoder->ProcessMessage(MFT_MESSAGE_NOTIFY_BEGIN_STREAMING, 0);
  auto drain = [&]() -> bool {
    for (;;) {
      ComPtr<IMFSample> sample;
      ComPtr<IMFMediaBuffer> buffer;
      if (FAILED(MFCreateSample(&sample)) ||
          FAILED(MFCreateMemoryBuffer(std::max<DWORD>(info.cbSize, 8192),
                                      &buffer)) ||
          FAILED(sample->AddBuffer(buffer.Get()))) {
        return false;
      }
      MFT_OUTPUT_DATA_BUFFER data = {};
      data.pSample = sample.Get();
      DWORD status = 0;
      const HRESULT result = encoder->ProcessOutput(0, 1, &data, &status);
      if (data.pEvents) data.pEvents->Release();
      if (result == MF_E_TRANSFORM_NEED_MORE_INPUT) return true;
      if (FAILED(result)) return false;
      BYTE* bytes = nullptr;
      DWORD size = 0;
      if (FAILED(buffer->Lock(&bytes, nullptr, &size))) return false;
      out->data.insert(out->data.end(), bytes, bytes + size);
      buffer->Unlock();
      if (size > 0) out->sizes.push_back(static_cast<int32_t>(size));
    }
  };
  constexpr size_t kStep = 4096;
  for (size_t at = 0; at < samples_.size(); at += kStep) {
    const size_t count = std::min(kStep, samples_.size() - at);
    ComPtr<IMFSample> sample;
    ComPtr<IMFMediaBuffer> buffer;
    BYTE* bytes = nullptr;
    const DWORD size = static_cast<DWORD>(count * sizeof(int16_t));
    if (FAILED(MFCreateSample(&sample)) ||
        FAILED(MFCreateMemoryBuffer(size, &buffer)) ||
        FAILED(buffer->Lock(&bytes, nullptr, nullptr))) {
      return false;
    }
    memcpy(bytes, samples_.data() + at, size);
    buffer->Unlock();
    buffer->SetCurrentLength(size);
    sample->AddBuffer(buffer.Get());
    sample->SetSampleTime(static_cast<LONGLONG>(at) * 10000000 / kRate);
    sample->SetSampleDuration(static_cast<LONGLONG>(count) * 10000000 / kRate);
    HRESULT result = encoder->ProcessInput(0, sample.Get(), 0);
    if (result == MF_E_NOTACCEPTING) {
      if (!drain()) return false;
      result = encoder->ProcessInput(0, sample.Get(), 0);
    }
    if (FAILED(result) || !drain()) return false;
  }
  encoder->ProcessMessage(MFT_MESSAGE_NOTIFY_END_OF_STREAM, 0);
  encoder->ProcessMessage(MFT_MESSAGE_COMMAND_DRAIN, 0);
  return drain() && !out->sizes.empty();
}
