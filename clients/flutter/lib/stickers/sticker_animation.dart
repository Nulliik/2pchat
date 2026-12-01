import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';

import '../engine/engine_service.dart';
import '../media/media_files.dart';
import '../profile/picture_limits.dart';

/// Larger animations would not fit into a sticker at a reasonable quality.
const _side = 320;
const _maxMillis = 5000;

/// The shortest time a frame is shown, so five seconds fit into 100 frames.
const _minMillis = 50;

/// An animated sticker of a GIF or WebP, or null if [data] does not move.
Future<Uint8List?> animatePicture(EngineService engine, Uint8List data) async {
  if (!await pictureFits(data)) return null;
  ui.ImmutableBuffer? buffer;
  ui.ImageDescriptor? descriptor;
  ui.Codec? codec;
  try {
    buffer = await ui.ImmutableBuffer.fromUint8List(data);
    descriptor = await ui.ImageDescriptor.encoded(buffer);
    final scale = math.min(
      1.0,
      _side / math.max(descriptor.width, descriptor.height),
    );
    codec = await descriptor.instantiateCodec(
      targetWidth: math.max(1, (descriptor.width * scale).floor()),
      targetHeight: math.max(1, (descriptor.height * scale).floor()),
    );
    if (codec.frameCount < 2) return null;
    await engine.startAnimation();
    var more = true;
    for (var i = 0; more && i < codec.frameCount;) {
      final frame = await codec.getNextFrame();
      i++;
      final Uint8List pixels;
      final width = frame.image.width;
      final height = frame.image.height;
      try {
        pixels = (await frame.image.toByteData(
          format: ui.ImageByteFormat.rawStraightRgba,
        ))!.buffer.asUint8List();
      } finally {
        frame.image.dispose();
      }
      var millis = _duration(frame);
      // Frames that follow too fast are left out.
      while (millis < _minMillis && i < codec.frameCount) {
        final next = await codec.getNextFrame();
        next.image.dispose();
        i++;
        millis += _duration(next);
      }
      more = await engine.addAnimationFrame(
        pixels,
        width: width,
        height: height,
        millis: millis,
      );
    }
    return await engine.endAnimation();
  } on EngineFailure {
    rethrow;
  } catch (_) {
    return null;
  } finally {
    codec?.dispose();
    descriptor?.dispose();
    buffer?.dispose();
  }
}

/// Very short times mean "as fast as possible", which viewers slow down.
int _duration(ui.FrameInfo frame) {
  final millis = frame.duration.inMilliseconds;
  return millis < 20 ? 100 : millis;
}

/// An animated sticker of the first seconds of a video.
Future<Uint8List> animateVideo(EngineService engine, String file) =>
    VideoFrames.open(
      file: file,
      side: _side,
      use: (length, next) async {
        final millis = length > Duration.zero
            ? math.min(length.inMilliseconds, _maxMillis)
            : _maxMillis;
        await engine.startAnimation();
        var more = true;
        for (var at = 0; more && at < millis; at += _minMillis) {
          final frame = await next(at);
          if (frame == null) break;
          more = await engine.addAnimationFrame(
            frame.pixels,
            width: frame.width,
            height: frame.height,
            millis: math.min(_minMillis, millis - at),
          );
        }
        return engine.endAnimation();
      },
    );
