#ifndef RUNNER_SEALED_STREAM_H_
#define RUNNER_SEALED_STREAM_H_

#include <windows.h>

#include <mfidl.h>
#include <objidl.h>
#include <wrl/client.h>

#include <string>

// Opens a file of the sealed store by the engine's handle, or a file the user
// chose by its path. Nothing is written to the disk.
bool OpenMediaStream(long long handle, const std::wstring& path,
                     IMFByteStream** stream);

// Makes an empty file in the engine's memory, to write; returns its handle, or
// -1.
long long CreateDraft(IStream** stream);
long long DraftSize(long long draft);
void CloseDraft(long long draft);

// UTF-8 to UTF-16; empty if the text is not valid.
std::wstring WideText(const std::string& text);

#endif  // RUNNER_SEALED_STREAM_H_
