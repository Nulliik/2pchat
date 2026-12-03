#include "video_frames.h"

#include <mfapi.h>
#include <mferror.h>
#include <propvarutil.h>

#include <algorithm>
#include <cstdlib>
#include <optional>
#include <variant>
#include <vector>

#include "sealed_stream.h"

using Microsoft::WRL::ComPtr;

namespace {

constexpr DWORD kVideo =
    static_cast<DWORD>(MF_SOURCE_READER_FIRST_VIDEO_STREAM);
constexpr UINT32 kMaxPixels = 4096u * 4096u;

// The shown part of a decoded picture of width x height. Decoders pad pictures
// to whole blocks, as 40x24 to 48x32, and leave noise in the padding.
struct Aperture {
  UINT32 left = 0, top = 0, width = 0, height = 0;
};

bool ReadAperture(IMFMediaType* type, const GUID& key, UINT32 width,
                  UINT32 height, Aperture* aperture) {
  MFVideoArea area{};
  UINT32 size = 0;
  if (!type ||
      FAILED(type->GetBlob(key, reinterpret_cast<UINT8*>(&area), sizeof(area),
                           &size)) ||
      size != sizeof(area) || area.OffsetX.value < 0 ||
      area.OffsetY.value < 0 || area.Area.cx <= 0 || area.Area.cy <= 0) {
    return false;
  }
  const auto left = static_cast<UINT32>(area.OffsetX.value);
  const auto top = static_cast<UINT32>(area.OffsetY.value);
  const auto shown_width = static_cast<UINT32>(area.Area.cx);
  const auto shown_height = static_cast<UINT32>(area.Area.cy);
  if (left >= width || top >= height || shown_width > width - left ||
      shown_height > height - top) {
    return false;
  }
  *aperture = {left, top, shown_width, shown_height};
  return true;
}

Aperture ShownPart(IMFMediaType* type, UINT32 width, UINT32 height) {
  Aperture aperture{0, 0, width, height};
  if (!ReadAperture(type, MF_MT_MINIMUM_DISPLAY_APERTURE, width, height,
                    &aperture)) {
    ReadAperture(type, MF_MT_GEOMETRIC_APERTURE, width, height, &aperture);
  }
  return aperture;
}

const flutter::EncodableValue* Find(const flutter::EncodableValue* arguments,
                                    const char* key) {
  const auto* map =
      arguments ? std::get_if<flutter::EncodableMap>(arguments) : nullptr;
  if (!map) return nullptr;
  auto found = map->find(flutter::EncodableValue(key));
  return found == map->end() ? nullptr : &found->second;
}

std::optional<int64_t> Number(const flutter::EncodableValue* value) {
  if (!value) return std::nullopt;
  if (const auto* narrow = std::get_if<int32_t>(value)) return *narrow;
  if (const auto* wide = std::get_if<int64_t>(value)) return *wide;
  return std::nullopt;
}

}  // namespace

VideoFrames::VideoFrames(flutter::BinaryMessenger* messenger)
    : channel_(messenger, "2pchat/video_frames",
               &flutter::StandardMethodCodec::GetInstance()) {
  channel_.SetMethodCallHandler([this](const auto& call, auto result) {
    if (call.method_name() == "open") {
      const auto* path_value = Find(call.arguments(), "path");
      const auto* path =
          path_value ? std::get_if<std::string>(path_value) : nullptr;
      const auto side = Number(Find(call.arguments(), "side"));
      int64_t millis = 0;
      const auto handle = Number(Find(call.arguments(), "handle"));
      if ((path || handle) && side && *side >= 16 && *side <= 1024 &&
          Open(handle.value_or(0), path ? *path : std::string(),
               static_cast<int>(*side), &millis)) {
        result->Success(flutter::EncodableValue(millis));
      } else {
        Close();
        result->Error("video", "Could not open the video");
      }
    } else if (call.method_name() == "next") {
      const auto at = Number(Find(call.arguments(), "at"));
      const auto* seek_value = Find(call.arguments(), "seek");
      const auto* seek = seek_value ? std::get_if<bool>(seek_value) : nullptr;
      result->Success(at ? Next(*at, seek && *seek)
                         : flutter::EncodableValue());
    } else if (call.method_name() == "close") {
      Close();
      result->Success();
    } else {
      result->NotImplemented();
    }
  });
}

VideoFrames::~VideoFrames() {
  channel_.SetMethodCallHandler(nullptr);
  Close();
}

bool VideoFrames::Open(long long handle, const std::string& path, int side,
                       int64_t* millis) {
  Close();
  if (FAILED(MFStartup(MF_VERSION, MFSTARTUP_LITE))) return false;
  started_ = true;
  side_ = side;

  ComPtr<IMFAttributes> attributes;
  ComPtr<IMFByteStream> stream;
  if (FAILED(MFCreateAttributes(&attributes, 1)) ||
      FAILED(attributes->SetUINT32(MF_SOURCE_READER_ENABLE_VIDEO_PROCESSING,
                                   TRUE)) ||
      !OpenMediaStream(handle, WideText(path), &stream) ||
      FAILED(MFCreateSourceReaderFromByteStream(stream.Get(), attributes.Get(),
                                                &reader_))) {
    return false;
  }
  reader_->SetStreamSelection(
      static_cast<DWORD>(MF_SOURCE_READER_ALL_STREAMS), FALSE);
  if (FAILED(reader_->SetStreamSelection(kVideo, TRUE))) return false;

  ComPtr<IMFMediaType> native;
  rotation_ = 0;
  if (SUCCEEDED(reader_->GetNativeMediaType(kVideo, 0, &native))) {
    rotation_ = static_cast<int>(
        MFGetAttributeUINT32(native.Get(), MF_MT_VIDEO_ROTATION, 0));
  }
  ComPtr<IMFMediaType> wanted;
  if (FAILED(MFCreateMediaType(&wanted)) ||
      FAILED(wanted->SetGUID(MF_MT_MAJOR_TYPE, MFMediaType_Video)) ||
      FAILED(wanted->SetGUID(MF_MT_SUBTYPE, MFVideoFormat_RGB32)) ||
      FAILED(reader_->SetCurrentMediaType(kVideo, nullptr, wanted.Get()))) {
    return false;
  }
  PROPVARIANT duration;
  PropVariantInit(&duration);
  LONGLONG ticks = 0;
  if (SUCCEEDED(reader_->GetPresentationAttribute(
          static_cast<DWORD>(MF_SOURCE_READER_MEDIASOURCE), MF_PD_DURATION,
          &duration))) {
    PropVariantToInt64(duration, &ticks);
  }
  PropVariantClear(&duration);
  *millis = ticks / 10000;
  return true;
}

flutter::EncodableValue VideoFrames::Next(int64_t at_millis, bool seek) {
  if (!reader_) return flutter::EncodableValue();
  if (seek) {
    // Media Foundation goes to the whole frame before.
    PROPVARIANT position;
    InitPropVariantFromInt64(at_millis * 10000, &position);
    reader_->SetCurrentPosition(GUID_NULL, position);
    at_millis = 0;
  }
  ComPtr<IMFSample> sample;
  for (;;) {
    DWORD flags = 0;
    LONGLONG time = 0;
    sample.Reset();
    if (FAILED(reader_->ReadSample(kVideo, 0, nullptr, &flags, &time,
                                   &sample)) ||
        (flags & (MF_SOURCE_READERF_ENDOFSTREAM | MF_SOURCE_READERF_ERROR))) {
      return flutter::EncodableValue();
    }
    if (sample && time / 10000 >= at_millis) break;
  }

  ComPtr<IMFMediaType> type;
  UINT32 width = 0, height = 0;
  if (FAILED(reader_->GetCurrentMediaType(kVideo, &type)) ||
      FAILED(MFGetAttributeSize(type.Get(), MF_MT_FRAME_SIZE, &width,
                                &height)) ||
      width == 0 || height == 0 || width > kMaxPixels / height) {
    return flutter::EncodableValue();
  }
  const auto stride = static_cast<INT32>(MFGetAttributeUINT32(
      type.Get(), MF_MT_DEFAULT_STRIDE, width * 4));
  ComPtr<IMFMediaBuffer> buffer;
  BYTE* data = nullptr;
  DWORD length = 0;
  if (FAILED(sample->ConvertToContiguousBuffer(&buffer)) ||
      FAILED(buffer->Lock(&data, nullptr, &length))) {
    return flutter::EncodableValue();
  }
  const Aperture shown = ShownPart(type.Get(), width, height);
  const size_t step = static_cast<size_t>(std::abs(stride));
  std::vector<uint8_t> out;
  UINT32 out_width = 0, out_height = 0;
  if (step >= static_cast<size_t>(width) * 4 && step * height <= length) {
    const bool turned = rotation_ == 90 || rotation_ == 270;
    const UINT32 shown_width = turned ? shown.height : shown.width;
    const UINT32 shown_height = turned ? shown.width : shown.height;
    const double scale =
        std::min(1.0, static_cast<double>(side_) /
                          std::max(shown_width, shown_height));
    out_width = std::max<UINT32>(1, static_cast<UINT32>(shown_width * scale));
    out_height = std::max<UINT32>(1, static_cast<UINT32>(shown_height * scale));
    out.resize(static_cast<size_t>(out_width) * out_height * 4);
    for (UINT32 y = 0; y < out_height; ++y) {
      const UINT32 y0 = y * shown_height / out_height;
      const UINT32 y1 = std::max(y0 + 1, (y + 1) * shown_height / out_height);
      for (UINT32 x = 0; x < out_width; ++x) {
        const UINT32 x0 = x * shown_width / out_width;
        const UINT32 x1 = std::max(x0 + 1, (x + 1) * shown_width / out_width);
        uint64_t sums[3] = {0, 0, 0};
        for (UINT32 v = y0; v < y1; ++v) {
          for (UINT32 u = x0; u < x1; ++u) {
            // The stored picture is turned counter-clockwise by rotation_.
            UINT32 sx = u, sy = v;
            if (rotation_ == 90) {
              sx = v;
              sy = shown.height - 1 - u;
            } else if (rotation_ == 180) {
              sx = shown.width - 1 - u;
              sy = shown.height - 1 - v;
            } else if (rotation_ == 270) {
              sx = shown.width - 1 - v;
              sy = u;
            }
            sx += shown.left;
            sy += shown.top;
            const size_t row = stride < 0 ? height - 1 - sy : sy;
            const BYTE* pixel = data + row * step + static_cast<size_t>(sx) * 4;
            sums[0] += pixel[2];
            sums[1] += pixel[1];
            sums[2] += pixel[0];
          }
        }
        const uint64_t count = static_cast<uint64_t>(y1 - y0) * (x1 - x0);
        uint8_t* target = &out[(static_cast<size_t>(y) * out_width + x) * 4];
        for (int i = 0; i < 3; ++i) {
          target[i] = static_cast<uint8_t>(sums[i] / count);
        }
        target[3] = 255;
      }
    }
  }
  buffer->Unlock();
  if (out.empty()) return flutter::EncodableValue();
  return flutter::EncodableValue(flutter::EncodableMap{
      {flutter::EncodableValue("width"),
       flutter::EncodableValue(static_cast<int32_t>(out_width))},
      {flutter::EncodableValue("height"),
       flutter::EncodableValue(static_cast<int32_t>(out_height))},
      {flutter::EncodableValue("data"),
       flutter::EncodableValue(std::move(out))},
  });
}

void VideoFrames::Close() {
  reader_.Reset();
  if (started_) MFShutdown();
  started_ = false;
}
