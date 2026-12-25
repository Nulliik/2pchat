import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart';

import 'native_peer_api.dart';
import 'peer_attachment.dart';

const _android = MethodChannel('2pchat/preview_attachment_files');

Future<({String name, Uint8List bytes})?> pickPeerAttachment() async {
  if (Platform.isAndroid) {
    try {
      final file = await _android.invokeMapMethod<String, Object?>('choose');
      if (file == null) return null;
      return (name: file['name'] as String, bytes: file['bytes'] as Uint8List);
    } on PlatformException catch (error) {
      throw PeerFailure(error.code);
    }
  }

  final file = await FilePicker.pickFile();
  if (file == null) return null;
  final size = await file.length();
  if (size == null || size < 1 || size > maxPeerAttachmentBytes) {
    throw const PeerFailure('attachmentSize');
  }
  final bytes = Uint8List(size);
  try {
    var offset = 0;
    await for (final block in file.readAsByteStream()) {
      if (block.length > size - offset) {
        throw const PeerFailure('attachmentSize');
      }
      bytes.setRange(offset, offset + block.length, block);
      offset += block.length;
    }
    if (offset != size) throw const PeerFailure('attachmentSize');
    return (name: file.name, bytes: bytes);
  } catch (_) {
    bytes.fillRange(0, bytes.length, 0);
    rethrow;
  }
}
