import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';

import 'package:ffi/ffi.dart';
import 'package:path/path.dart' as path;

typedef _NativeCall = Pointer<Utf8> Function(Pointer<Utf8>, Int32);

class PeerFailure implements Exception {
  const PeerFailure(this.code);
  final String code;
}

Future<Map<String, Object?>> callPreview(Map<String, Object?> command) {
  final request = jsonEncode(command);
  return Isolate.run(() => _call(request));
}

Map<String, Object?> _call(String request) {
  final library = DynamicLibrary.open(
    Platform.isWindows
        ? path.join(
            path.dirname(Platform.resolvedExecutable),
            '2pchat_preview.dll',
          )
        : 'lib2pchat_preview.so',
  );
  final call = library
      .lookupFunction<_NativeCall, Pointer<Utf8> Function(Pointer<Utf8>, int)>(
        'PreviewCall',
      );
  final free = library
      .lookupFunction<
        Void Function(Pointer<Utf8>),
        void Function(Pointer<Utf8>)
      >('PreviewFree');
  return using((arena) {
    final response = call(
      request.toNativeUtf8(allocator: arena),
      utf8.encode(request).length,
    );
    if (response == nullptr) throw const PeerFailure('native');
    try {
      return decodePreviewResponse(response.toDartString());
    } finally {
      free(response);
    }
  });
}

Map<String, Object?> decodePreviewResponse(String json) {
  final reply = (jsonDecode(json) as Map).cast<String, Object?>();
  if (reply['error'] case final String error) throw PeerFailure(error);
  return reply;
}
