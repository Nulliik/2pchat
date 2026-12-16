import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:path/path.dart' as path;

import '../engine/engine_service.dart';
import '../stickers/sticker_packs.dart';
import 'media_files.dart';

/// Small pictures of files: made here for pictures and videos that are sent,
/// carried with the offer, and shown while a file is offered and arriving.
class FilePreviews {
  FilePreviews(this._engine);

  /// The longest side of a preview, as the engine takes it.
  static const side = 320;

  static const _pictures = ['.jpg', '.jpeg', '.png', '.gif', '.webp', '.bmp'];
  static const _maxPicture = 16 * 1024 * 1024;

  final EngineService _engine;
  final _shown = <String, Future<Uint8List?>>{};

  /// The preview of a file, kept while it is likely to be shown again.
  Future<Uint8List?> of(String peer, String meta, {required bool outgoing}) {
    if (_shown.length > 48) _shown.clear();
    return _shown['$outgoing|$peer|$meta'] ??= _engine.filePreview(
      peer,
      meta,
      outgoing: outgoing,
    );
  }

  /// Makes the preview of the prepared file [meta] for [peer] when it is a
  /// picture or a video. A file without one is sent all the same.
  Future<void> make(String peer, String meta) async {
    try {
      final fields = jsonDecode(meta) as Map<String, Object?>;
      final name = fields['file_name'] as String? ?? '';
      final size = (fields['file_size'] as num?)?.toInt() ?? 0;
      if (fields['view_once'] == true) return;
      final ui.Image? image;
      if (isVideoName(name)) {
        image = await _videoFrame(peer, meta);
      } else if (_pictures.contains(path.extension(name).toLowerCase()) &&
          size <= _maxPicture &&
          !isSticker(name, size)) {
        image = await _picture(
          await _engine.readFile(peer, meta, outgoing: true),
        );
      } else {
        return;
      }
      if (image == null) return;
      final png = await image.toByteData(format: ui.ImageByteFormat.png);
      image.dispose();
      if (png == null) return;
      final preview = await _engine.encodePicture(
        png.buffer.asUint8List(),
        PictureFormat.preview,
      );
      await _engine.setFilePreview(meta, preview);
    } catch (_) {
      // Not a picture after all, or one the decoder cannot read.
    }
  }

  Future<ui.Image?> _picture(Uint8List bytes) async {
    final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
    final descriptor = await ui.ImageDescriptor.encoded(buffer);
    try {
      if (descriptor.width < 1 || descriptor.height < 1) return null;
      final scale = math.min(
        1.0,
        side / math.max(descriptor.width, descriptor.height),
      );
      final codec = await descriptor.instantiateCodec(
        targetWidth: math.max(1, (descriptor.width * scale).floor()),
        targetHeight: math.max(1, (descriptor.height * scale).floor()),
      );
      final frame = await codec.getNextFrame();
      codec.dispose();
      return frame.image;
    } finally {
      descriptor.dispose();
      buffer.dispose();
    }
  }

  Future<ui.Image?> _videoFrame(String peer, String meta) async {
    final handle = await _engine.openMedia(peer, meta, outgoing: true);
    try {
      return await VideoFrames.open(
        handle: handle,
        side: side,
        use: (length, next) async {
          final frame = await next(0);
          if (frame == null) return null;
          final done = Completer<ui.Image>();
          ui.decodeImageFromPixels(
            frame.pixels,
            frame.width,
            frame.height,
            ui.PixelFormat.rgba8888,
            done.complete,
          );
          return done.future;
        },
      );
    } finally {
      await _engine.closeMedia(handle);
    }
  }
}
