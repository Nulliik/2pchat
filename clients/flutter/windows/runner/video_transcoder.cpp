#include "video_transcoder.h"

#include <windows.h>

#include <codecapi.h>
#include <mfapi.h>
#include <mferror.h>
#include <mfidl.h>
#include <mfreadwrite.h>
#include <propvarutil.h>
#include <wrl/client.h>

#include <algorithm>
#include <utility>
#include <variant>

#include "sealed_stream.h"

using flutter::EncodableMap;
using flutter::EncodableValue;
using Microsoft::WRL::ComPtr;

namespace {

constexpr DWORD kVideo =
    static_cast<DWORD>(MF_SOURCE_READER_FIRST_VIDEO_STREAM);
constexpr DWORD kAudio =
    static_cast<DWORD>(MF_SOURCE_READER_FIRST_AUDIO_STREAM);
constexpr UINT32 kMaxPixels = 4096u * 4096u;

int64_t Integer(const EncodableValue* arguments, const char* key) {
  const auto* map =
      arguments ? std::get_if<EncodableMap>(arguments) : nullptr;
  if (!map) return 0;
  auto found = map->find(EncodableValue(key));
  if (found == map->end()) return 0;
  if (const auto* narrow = std::get_if<int32_t>(&found->second)) {
    return *narrow;
  }
  if (const auto* wide = std::get_if<int64_t>(&found->second)) return *wide;
  return 0;
}

std::string Text(const EncodableValue* arguments, const char* key) {
  const auto* map =
      arguments ? std::get_if<EncodableMap>(arguments) : nullptr;
  if (!map) return std::string();
  auto found = map->find(EncodableValue(key));
  if (found == map->end()) return std::string();
  const auto* text = std::get_if<std::string>(&found->second);
  return text ? *text : std::string();
}

UINT32 Even(double value) {
  return std::max<UINT32>(2, static_cast<UINT32>(value / 2 + 0.5) * 2);
}

// Asks for pictures of another size. The reader's video processor scales.
bool SetUpVideo(IMFSourceReader* reader, IMFSinkWriter* writer, int side,
                int bitrate, DWORD* stream) {
  ComPtr<IMFMediaType> native;
  UINT32 width = 0, height = 0, over = 0, under = 1;
  if (FAILED(reader->GetNativeMediaType(kVideo, 0, &native)) ||
      FAILED(MFGetAttributeSize(native.Get(), MF_MT_FRAME_SIZE, &width,
                                &height)) ||
      width == 0 || height == 0 || width > kMaxPixels / height) {
    return false;
  }
  if (FAILED(MFGetAttributeRatio(native.Get(), MF_MT_FRAME_RATE, &over,
                                 &under)) ||
      over == 0 || under == 0 || over / under > 240) {
    over = 30;
    under = 1;
  }
  const double scale =
      side == 0 ? 1.0
                : std::min(1.0, static_cast<double>(side) /
                                    std::min(width, height));
  // The video processor also turns the picture.
  const UINT32 rotation =
      MFGetAttributeUINT32(native.Get(), MF_MT_VIDEO_ROTATION, 0);
  if (rotation == 90 || rotation == 270) std::swap(width, height);
  const UINT32 out_width = Even(width * scale);
  const UINT32 out_height = Even(height * scale);

  ComPtr<IMFMediaType> pictures;
  if (FAILED(MFCreateMediaType(&pictures)) ||
      FAILED(pictures->SetGUID(MF_MT_MAJOR_TYPE, MFMediaType_Video)) ||
      FAILED(pictures->SetGUID(MF_MT_SUBTYPE, MFVideoFormat_NV12)) ||
      FAILED(MFSetAttributeSize(pictures.Get(), MF_MT_FRAME_SIZE, out_width,
                                out_height)) ||
      FAILED(MFSetAttributeRatio(pictures.Get(), MF_MT_FRAME_RATE, over,
                                 under)) ||
      FAILED(pictures->SetUINT32(MF_MT_INTERLACE_MODE,
                                 MFVideoInterlace_Progressive)) ||
      FAILED(MFSetAttributeRatio(pictures.Get(), MF_MT_PIXEL_ASPECT_RATIO, 1,
                                 1)) ||
      FAILED(reader->SetCurrentMediaType(kVideo, nullptr, pictures.Get()))) {
    return false;
  }
  ComPtr<IMFMediaType> actual;
  if (FAILED(reader->GetCurrentMediaType(kVideo, &actual))) return false;

  ComPtr<IMFMediaType> encoded;
  if (FAILED(MFCreateMediaType(&encoded)) ||
      FAILED(encoded->SetGUID(MF_MT_MAJOR_TYPE, MFMediaType_Video)) ||
      FAILED(encoded->SetGUID(MF_MT_SUBTYPE, MFVideoFormat_H264)) ||
      FAILED(encoded->SetUINT32(MF_MT_AVG_BITRATE, bitrate)) ||
      FAILED(encoded->SetUINT32(MF_MT_INTERLACE_MODE,
                                MFVideoInterlace_Progressive)) ||
      FAILED(encoded->SetUINT32(MF_MT_MPEG2_PROFILE,
                                eAVEncH264VProfile_Main)) ||
      FAILED(MFSetAttributeSize(encoded.Get(), MF_MT_FRAME_SIZE, out_width,
                                out_height)) ||
      FAILED(MFSetAttributeRatio(encoded.Get(), MF_MT_FRAME_RATE, over,
                                 under)) ||
      FAILED(MFSetAttributeRatio(encoded.Get(), MF_MT_PIXEL_ASPECT_RATIO, 1,
                                 1))) {
    return false;
  }
  return SUCCEEDED(writer->AddStream(encoded.Get(), stream)) &&
         SUCCEEDED(writer->SetInputMediaType(*stream, actual.Get(), nullptr));
}

bool SetUpAudio(IMFSourceReader* reader, IMFSinkWriter* writer,
                DWORD* stream) {
  ComPtr<IMFMediaType> native;
  if (FAILED(reader->GetNativeMediaType(kAudio, 0, &native))) return false;
  // The encoder knows these rates and up to two channels; the reader adapts.
  const UINT32 rate =
      MFGetAttributeUINT32(native.Get(), MF_MT_AUDIO_SAMPLES_PER_SECOND, 0) ==
              44100
          ? 44100
          : 48000;
  const UINT32 channels = std::min<UINT32>(
      2, std::max<UINT32>(1, MFGetAttributeUINT32(native.Get(),
                                                  MF_MT_AUDIO_NUM_CHANNELS, 1)));
  ComPtr<IMFMediaType> pcm;
  if (FAILED(MFCreateMediaType(&pcm)) ||
      FAILED(pcm->SetGUID(MF_MT_MAJOR_TYPE, MFMediaType_Audio)) ||
      FAILED(pcm->SetGUID(MF_MT_SUBTYPE, MFAudioFormat_PCM)) ||
      FAILED(pcm->SetUINT32(MF_MT_AUDIO_BITS_PER_SAMPLE, 16)) ||
      FAILED(pcm->SetUINT32(MF_MT_AUDIO_SAMPLES_PER_SECOND, rate)) ||
      FAILED(pcm->SetUINT32(MF_MT_AUDIO_NUM_CHANNELS, channels)) ||
      FAILED(pcm->SetUINT32(MF_MT_AUDIO_BLOCK_ALIGNMENT, channels * 2)) ||
      FAILED(pcm->SetUINT32(MF_MT_AUDIO_AVG_BYTES_PER_SECOND,
                            rate * channels * 2)) ||
      FAILED(reader->SetCurrentMediaType(kAudio, nullptr, pcm.Get()))) {
    return false;
  }
  ComPtr<IMFMediaType> actual;
  if (FAILED(reader->GetCurrentMediaType(kAudio, &actual))) return false;
  ComPtr<IMFMediaType> encoded;
  return SUCCEEDED(MFCreateMediaType(&encoded)) &&
         SUCCEEDED(encoded->SetGUID(MF_MT_MAJOR_TYPE, MFMediaType_Audio)) &&
         SUCCEEDED(encoded->SetGUID(MF_MT_SUBTYPE, MFAudioFormat_AAC)) &&
         SUCCEEDED(encoded->SetUINT32(MF_MT_AUDIO_BITS_PER_SAMPLE, 16)) &&
         SUCCEEDED(
             encoded->SetUINT32(MF_MT_AUDIO_SAMPLES_PER_SECOND, rate)) &&
         SUCCEEDED(
             encoded->SetUINT32(MF_MT_AUDIO_NUM_CHANNELS, channels)) &&
         SUCCEEDED(
             encoded->SetUINT32(MF_MT_AUDIO_AVG_BYTES_PER_SECOND, 16000)) &&
         SUCCEEDED(writer->AddStream(encoded.Get(), stream)) &&
         SUCCEEDED(writer->SetInputMediaType(*stream, actual.Get(), nullptr));
}

// Copies the wanted part of one stream at a time, whichever is behind.
struct Track {
  DWORD source = 0;
  DWORD target = 0;
  int64_t time = 0;
  bool used = false;
  bool ended = false;
  int written = 0;
};

}  // namespace

bool VideoTranscoder::Convert(Job* job, IStream* target) {
  ComPtr<IMFAttributes> attributes;
  ComPtr<IMFByteStream> input;
  ComPtr<IMFSourceReader> reader;
  if (FAILED(MFCreateAttributes(&attributes, 2)) ||
      FAILED(attributes->SetUINT32(
          MF_SOURCE_READER_ENABLE_ADVANCED_VIDEO_PROCESSING, TRUE)) ||
      // WebM would lose every second picture.
      FAILED(attributes->SetUINT32(MF_XVP_DISABLE_FRC, TRUE)) ||
      !OpenMediaStream(0, job->path, &input) ||
      FAILED(MFCreateSourceReaderFromByteStream(input.Get(), attributes.Get(),
                                                &reader))) {
    return false;
  }
  reader->SetStreamSelection(
      static_cast<DWORD>(MF_SOURCE_READER_ALL_STREAMS), FALSE);
  if (FAILED(reader->SetStreamSelection(kVideo, TRUE))) return false;
  const bool sound = SUCCEEDED(reader->SetStreamSelection(kAudio, TRUE));

  ComPtr<IMFByteStream> output;
  ComPtr<IMFAttributes> writing;
  ComPtr<IMFSinkWriter> writer;
  if (FAILED(MFCreateMFByteStreamOnStream(target, &output)) ||
      FAILED(MFCreateAttributes(&writing, 2)) ||
      FAILED(writing->SetGUID(MF_TRANSCODE_CONTAINERTYPE,
                              MFTranscodeContainerType_MPEG4)) ||
      // One thread writes both streams; waiting for one could block it.
      FAILED(writing->SetUINT32(MF_SINK_WRITER_DISABLE_THROTTLING, TRUE)) ||
      FAILED(MFCreateSinkWriterFromURL(nullptr, output.Get(), writing.Get(),
                                       &writer))) {
    return false;
  }
  Track tracks[2];
  tracks[0].source = kVideo;
  tracks[0].used = true;
  tracks[1].source = kAudio;
  tracks[1].used = sound;
  if (!SetUpVideo(reader.Get(), writer.Get(), job->side, job->bitrate,
                  &tracks[0].target) ||
      (sound && !SetUpAudio(reader.Get(), writer.Get(), &tracks[1].target))) {
    return false;
  }
  PROPVARIANT position;
  InitPropVariantFromInt64(job->from, &position);
  if ((job->from > 0 &&
       FAILED(reader->SetCurrentPosition(GUID_NULL, position))) ||
      FAILED(writer->BeginWriting())) {
    return false;
  }

  for (;;) {
    if (job->cancelled) return false;
    Track* track = nullptr;
    for (auto& candidate : tracks) {
      if (candidate.used && !candidate.ended &&
          (!track || candidate.time < track->time)) {
        track = &candidate;
      }
    }
    if (!track) break;
    DWORD flags = 0;
    LONGLONG time = 0;
    ComPtr<IMFSample> sample;
    if (FAILED(reader->ReadSample(track->source, 0, nullptr, &flags, &time,
                                  &sample)) ||
        (flags & MF_SOURCE_READERF_ERROR)) {
      return false;
    }
    if ((flags & MF_SOURCE_READERF_ENDOFSTREAM) ||
        (sample && time >= job->to)) {
      track->ended = true;
      writer->NotifyEndOfSegment(track->target);
      continue;
    }
    if (!sample) continue;
    track->time = time;
    if (time < job->from) continue;
    if (FAILED(sample->SetSampleTime(time - job->from)) ||
        FAILED(writer->WriteSample(track->target, sample.Get()))) {
      return false;
    }
    ++track->written;
    if (track == &tracks[0]) {
      job->progress = std::min(1.0, static_cast<double>(time - job->from) /
                                        (job->to - job->from));
      // Pictures that the encoder has not taken yet are large.
      MF_SINK_WRITER_STATISTICS statistics = {sizeof(statistics)};
      while (!job->cancelled &&
             SUCCEEDED(writer->GetStatistics(track->target, &statistics)) &&
             statistics.qwNumSamplesReceived >
                 statistics.qwNumSamplesEncoded + 60) {
        Sleep(5);
      }
    }
  }
  return tracks[0].written > 0 && SUCCEEDED(writer->Finalize()) &&
         !job->cancelled;
}

void VideoTranscoder::Run(Job* job) {
  const HRESULT com = CoInitializeEx(nullptr, COINIT_MULTITHREADED);
  if (SUCCEEDED(MFStartup(MF_VERSION))) {
    {
      ComPtr<IStream> target;
      const long long draft = CreateDraft(&target);
      if (draft >= 0) {
        if (Convert(job, target.Get()) && DraftSize(draft) > 0) {
          job->draft = draft;
        } else {
          CloseDraft(draft);
        }
      }
    }
    MFShutdown();
  }
  if (SUCCEEDED(com)) CoUninitialize();
  job->finished = true;
}

VideoTranscoder::VideoTranscoder(flutter::BinaryMessenger* messenger)
    : channel_(messenger, "2pchat/video_transcoder",
               &flutter::StandardMethodCodec::GetInstance()) {
  channel_.SetMethodCallHandler([this](const auto& call, auto result) {
    const auto* arguments = call.arguments();
    if (call.method_name() == "start") {
      Stop();
      auto job = std::make_unique<Job>();
      job->path = WideText(Text(arguments, "path"));
      job->from = Integer(arguments, "from") * 10000;
      job->to = Integer(arguments, "to") * 10000;
      job->side = static_cast<int>(Integer(arguments, "side"));
      job->bitrate = static_cast<int>(Integer(arguments, "bitrate"));
      if (job->path.empty() || job->from < 0 || job->to <= job->from ||
          job->side < 0 || job->side > 4096 || job->bitrate < 50000 ||
          job->bitrate > 50000000) {
        result->Error("video", "Could not convert the video");
        return;
      }
      Job* running = job.get();
      job_ = std::move(job);
      running->worker = std::thread(Run, running);
      result->Success();
    } else if (call.method_name() == "state") {
      EncodableMap state = {
          {EncodableValue("progress"),
           EncodableValue(job_ ? job_->progress.load() : 0.0)},
          {EncodableValue("finished"),
           EncodableValue(!job_ || job_->finished.load())},
      };
      if (job_ && job_->finished) {
        job_->worker.join();
        if (job_->draft >= 0) {
          state[EncodableValue("draft")] =
              EncodableValue(static_cast<int64_t>(job_->draft));
        }
        job_.reset();
      }
      result->Success(EncodableValue(state));
    } else if (call.method_name() == "cancel") {
      if (job_) job_->cancelled = true;
      result->Success();
    } else {
      result->NotImplemented();
    }
  });
}

VideoTranscoder::~VideoTranscoder() {
  channel_.SetMethodCallHandler(nullptr);
  Stop();
}

void VideoTranscoder::Stop() {
  if (!job_) return;
  job_->cancelled = true;
  job_->worker.join();
  if (job_->draft >= 0) CloseDraft(job_->draft);
  job_.reset();
}
