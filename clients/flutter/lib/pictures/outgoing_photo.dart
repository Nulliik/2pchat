import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:path/path.dart' as path;

import '../profile/picture_limits.dart';

/// JPEG, PNG and WebP go through the lossless cleaner in the engine.
/// For photos requiring a platform decoder, send just the rendered pixels.
/// Keep signature checks aligned with needsPhotoDecoder in the Go engine.
bool _needsDecoder(Uint8List header) {
  if (header.length >= 18 && header[0] == 66 && header[1] == 77) {
    final dib = ByteData.sublistView(header).getUint32(14, Endian.little);
    return const {12, 16, 40, 52, 56, 64, 108, 124}.contains(dib);
  }
  if (header.length < 12 || String.fromCharCodes(header, 4, 8) != 'ftyp') {
    return false;
  }
  return const {
    'heic',
    'heix',
    'hevc',
    'hevx',
    'heim',
    'heis',
    'hevm',
    'hevs',
    'mif1',
    'msf1',
    'avif',
    'avis',
  }.contains(String.fromCharCodes(header, 8, 12));
}

/// A null result delegates the original to the engine. A decode error must
/// stop sending, even if a caller normally falls back to attaching a file.
Future<({Uint8List bytes, String name})?> outgoingPhoto(
  String source,
  String name,
) async {
  final file = await File(source).open();
  final Uint8List data;
  try {
    if (!_needsDecoder(await file.read(18))) return null;
    final size = await file.length();
    if (size > 100 * 1024 * 1024) throw const FormatException();
    await file.setPosition(0);
    data = await file.read(size);
    if (data.length != size) throw const FormatException();
  } finally {
    await file.close();
  }
  if (!await pictureFits(data)) throw const FormatException();
  final codec = await ui.instantiateImageCodec(data);
  try {
    if (codec.frameCount != 1) throw const FormatException();
    final image = (await codec.getNextFrame()).image;
    try {
      final result = await image.toByteData(format: ui.ImageByteFormat.png);
      if (result == null) throw const FormatException();
      return (
        bytes: Uint8List.sublistView(result),
        name: '${path.basenameWithoutExtension(name)}.png',
      );
    } finally {
      image.dispose();
    }
  } finally {
    codec.dispose();
  }
}
