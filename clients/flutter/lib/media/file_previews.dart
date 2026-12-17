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
  final _oneTime = <String, Future<Uint8List?>>{};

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

  /// Builds a blurred thumbnail locally without exposing the original in the UI.
  Future<Uint8List?> oneTime(
    String peer,
    String meta, {
    required bool outgoing,
  }) {
    if (_oneTime.length >= 48) _oneTime.clear();
    return _oneTime['$outgoing|$peer|$meta'] ??= _makeOneTime(
      peer,
      meta,
      outgoing: outgoing,
    );
  }

  void forgetOneTime(String peer, String meta, {required bool outgoing}) {
    _oneTime.remove('$outgoing|$peer|$meta');
  }

  Future<Uint8List?> _makeOneTime(
    String peer,
    String meta, {
    required bool outgoing,
  }) async {
    try {
      final fields = jsonDecode(meta) as Map<String, Object?>;
      final name = fields['file_name'] as String? ?? '';
      final size = (fields['file_size'] as num?)?.toInt() ?? 0;
      ui.Image? image;
      if (isVideoName(name)) {
        final handle = await _engine.openOneTimeMedia(
          peer,
          meta,
          outgoing: outgoing,
        );
        try {
          image = await VideoFrames.open(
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
      } else if (_pictures.contains(path.extension(name).toLowerCase()) &&
          size <= _maxPicture) {
        image = await _picture(
          await _engine.readOneTimeFile(peer, meta, outgoing: outgoing),
        );
      }
      if (image == null) return null;
      try {
        final small = await _pictureFromImage(image, 8);
        try {
          final blurred = await _pictureFromImage(small, 96);
          try {
            final png = await blurred.toByteData(
              format: ui.ImageByteFormat.png,
            );
            return png?.buffer.asUint8List();
          } finally {
            blurred.dispose();
          }
        } finally {
          small.dispose();
        }
      } finally {
        image.dispose();
      }
    } catch (_) {
      return null;
    }
  }

  Future<ui.Image> _pictureFromImage(ui.Image image, int side) async {
    final scale =
        side / (image.width > image.height ? image.width : image.height);
    final width = (image.width * scale).round().clamp(1, side);
    final height = (image.height * scale).round().clamp(1, side);
    final recorder = ui.PictureRecorder();
    final canvas = ui.Canvas(recorder);
    canvas.drawImageRect(
      image,
      ui.Rect.fromLTWH(0, 0, image.width.toDouble(), image.height.toDouble()),
      ui.Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()),
      ui.Paint()..filterQuality = ui.FilterQuality.high,
    );
    final picture = recorder.endRecording();
    try {
      return await picture.toImage(width, height);
    } finally {
      picture.dispose();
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
