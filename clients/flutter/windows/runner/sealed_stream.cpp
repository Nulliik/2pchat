#include "sealed_stream.h"

#include <mfapi.h>
#include <objidl.h>
#include <wrl/implements.h>

#include <algorithm>
#include <mutex>

using Microsoft::WRL::ClassicCom;
using Microsoft::WRL::ComPtr;
using Microsoft::WRL::RuntimeClass;
using Microsoft::WRL::RuntimeClassFlags;

namespace {

using SizeFunction = long long(__cdecl*)(long long);
using ReadFunction = int(__cdecl*)(long long, long long, unsigned char*, int);

using WriteFunction = int(__cdecl*)(long long, long long, unsigned char*, int);
using CreateFunction = long long(__cdecl*)();
using CloseFunction = void(__cdecl*)(long long);

template <typename Function>
Function Exported(const char* name) {
  // Dart loaded the library; it stays for the life of the process.
  HMODULE library = GetModuleHandleW(L"2pchat_preview.dll");
  return library ? reinterpret_cast<Function>(GetProcAddress(library, name))
                 : nullptr;
}

// A stream over a file that the engine has open. Only drafts take writes.
class SealedStream
    : public RuntimeClass<RuntimeClassFlags<ClassicCom>, IStream> {
 public:
  bool Open(long long handle) {
    auto size = Exported<SizeFunction>("EngineMediaSize");
    read_ = Exported<ReadFunction>("EngineMediaRead");
    if (!size || !read_) return false;
    handle_ = handle;
    size_ = size(handle);
    return size_ > 0;
  }

  bool OpenDraft(long long handle) {
    read_ = Exported<ReadFunction>("EngineMediaRead");
    write_ = Exported<WriteFunction>("EngineMediaWrite");
    handle_ = handle;
    return read_ && write_;
  }

  IFACEMETHODIMP Read(void* buffer, ULONG size, ULONG* read) override {
    if (!buffer) return STG_E_INVALIDPOINTER;
    std::lock_guard<std::mutex> lock(mutex_);
    ULONG done = 0;
    while (done < size) {
      const int wanted = static_cast<int>(std::min<ULONG>(size - done, 1 << 20));
      const int got = read_(handle_, position_,
                            static_cast<unsigned char*>(buffer) + done, wanted);
      if (got < 0) return STG_E_READFAULT;
      if (got == 0) break;
      done += got;
      position_ += got;
    }
    if (read) *read = done;
    return done == size ? S_OK : S_FALSE;
  }

  IFACEMETHODIMP Seek(LARGE_INTEGER move, DWORD origin,
                      ULARGE_INTEGER* position) override {
    std::lock_guard<std::mutex> lock(mutex_);
    long long base = 0;
    if (origin == STREAM_SEEK_CUR) {
      base = position_;
    } else if (origin == STREAM_SEEK_END) {
      base = size_;
    } else if (origin != STREAM_SEEK_SET) {
      return STG_E_INVALIDFUNCTION;
    }
    const long long target = base + move.QuadPart;
    if (target < 0) return STG_E_INVALIDFUNCTION;
    position_ = target;
    if (position) position->QuadPart = static_cast<ULONGLONG>(target);
    return S_OK;
  }

  IFACEMETHODIMP Stat(STATSTG* stat, DWORD) override {
    if (!stat) return STG_E_INVALIDPOINTER;
    *stat = {};
    stat->type = STGTY_STREAM;
    stat->cbSize.QuadPart = static_cast<ULONGLONG>(size_);
    stat->grfMode = write_ ? STGM_READWRITE : STGM_READ;
    return S_OK;
  }

  IFACEMETHODIMP Write(const void* buffer, ULONG size,
                       ULONG* written) override {
    if (!write_) return STG_E_ACCESSDENIED;
    if (!buffer || size > 0x7fffffff) return STG_E_INVALIDPOINTER;
    std::lock_guard<std::mutex> lock(mutex_);
    // Go only reads what is written.
    auto* data = static_cast<unsigned char*>(const_cast<void*>(buffer));
    if (write_(handle_, position_, data, static_cast<int>(size)) < 0) {
      return STG_E_MEDIUMFULL;
    }
    position_ += size;
    size_ = std::max(size_, position_);
    if (written) *written = size;
    return S_OK;
  }
  IFACEMETHODIMP SetSize(ULARGE_INTEGER) override {
    return write_ ? S_OK : STG_E_ACCESSDENIED;
  }
  IFACEMETHODIMP CopyTo(IStream*, ULARGE_INTEGER, ULARGE_INTEGER*,
                        ULARGE_INTEGER*) override {
    return E_NOTIMPL;
  }
  IFACEMETHODIMP Commit(DWORD) override { return S_OK; }
  IFACEMETHODIMP Revert() override { return S_OK; }
  IFACEMETHODIMP LockRegion(ULARGE_INTEGER, ULARGE_INTEGER, DWORD) override {
    return E_NOTIMPL;
  }
  IFACEMETHODIMP UnlockRegion(ULARGE_INTEGER, ULARGE_INTEGER, DWORD) override {
    return E_NOTIMPL;
  }
  IFACEMETHODIMP Clone(IStream**) override { return E_NOTIMPL; }

 private:
  std::mutex mutex_;
  ReadFunction read_ = nullptr;
  WriteFunction write_ = nullptr;
  long long handle_ = 0;
  long long size_ = 0;
  long long position_ = 0;
};

}  // namespace

bool OpenMediaStream(long long handle, const std::wstring& path,
                     IMFByteStream** stream) {
  if (!path.empty()) {
    return SUCCEEDED(MFCreateFile(MF_ACCESSMODE_READ,
                                  MF_OPENMODE_FAIL_IF_NOT_EXIST,
                                  MF_FILEFLAGS_NONE, path.c_str(), stream));
  }
  ComPtr<SealedStream> sealed = Microsoft::WRL::Make<SealedStream>();
  return sealed && sealed->Open(handle) &&
         SUCCEEDED(MFCreateMFByteStreamOnStream(sealed.Get(), stream));
}

long long CreateDraft(IStream** stream) {
  auto create = Exported<CreateFunction>("EngineMediaCreate");
  if (!create) return -1;
  const long long draft = create();
  ComPtr<SealedStream> sealed = Microsoft::WRL::Make<SealedStream>();
  if (!sealed || !sealed->OpenDraft(draft)) {
    CloseDraft(draft);
    return -1;
  }
  *stream = sealed.Detach();
  return draft;
}

long long DraftSize(long long draft) {
  auto size = Exported<SizeFunction>("EngineMediaSize");
  return size ? size(draft) : -1;
}

void CloseDraft(long long draft) {
  if (auto close = Exported<CloseFunction>("EngineMediaClose")) close(draft);
}

std::wstring WideText(const std::string& text) {
  const int size =
      MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, text.data(),
                          static_cast<int>(text.size()), nullptr, 0);
  if (size <= 0) return std::wstring();
  std::wstring out(size, L'\0');
  MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, text.data(),
                      static_cast<int>(text.size()), out.data(), size);
  return out;
}
