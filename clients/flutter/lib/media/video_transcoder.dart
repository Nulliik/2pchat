import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'media_controller.dart';

/// The largest file both clients take.
const maxSentFile = 100 * 1024 * 1024;

const _soundRate = 128000;

enum VideoQuality {
  low(480, 1000000),
  medium(720, 2500000),
  high(1080, 5000000),
  original(0, 12000000);

  const VideoQuality(this.side, this.rate);

  /// The shorter side of the picture, or 0 to keep it.
  final int side;

  /// Bits of the picture in a second.
  final int rate;
}

/// What is sent: the file itself, or a part of it encoded again.
typedef VideoPlan = ({bool encode, int side, int rate, int size});

/// A video the user chose.
@immutable
class VideoSource {
  const VideoSource({
    required this.width,
    required this.height,
    required this.length,
    required this.size,
  });

  final double width;
  final double height;
  final Duration length;
  final int size;

  int get _rate => length == Duration.zero
      ? 0
      : size * 8000 ~/ length.inMilliseconds;

  /// How a part of [range] is sent, or null if it would not be what it says.
  VideoPlan? plan(VideoQuality quality, Duration range) {
    final whole = range >= length;
    if (quality == VideoQuality.original && whole && size <= maxSentFile) {
      return (encode: false, side: 0, rate: 0, size: size);
    }
    final side = math.min(width, height);
    final millis = range.inMilliseconds;
    if (millis < 1 || _rate < 1 || quality.side > side) return null;
    // Some room for the container.
    final room = maxSentFile * 0.95 * 8000 ~/ millis - _soundRate;
    final rate = [
      quality.rate,
      math.max(100000, _rate - _soundRate),
      room,
    ].reduce(math.min);
    if (rate < 100000) return null;
    final bytes = (rate + _soundRate) * millis ~/ 8000;
    final estimate = math.min(bytes, size * millis ~/ length.inMilliseconds);
    // Worth it only if it makes the video smaller.
    if (quality != VideoQuality.original &&
        size <= maxSentFile &&
        bytes * 10 > size * 9 * (millis / length.inMilliseconds)) {
      return null;
    }
    return (encode: true, side: quality.side, rate: rate, size: estimate);
  }

  /// What the user may choose from.
  List<VideoQuality> choices(Duration range) => [
    for (final quality in VideoQuality.values)
      if (plan(quality, range) != null) quality,
  ];
}

/// Cuts and compresses one video at a time.
class VideoTranscoder {
  VideoTranscoder({required this.discard});

  static const _channel = MethodChannel('2pchat/video_transcoder');

  /// Erases a draft that nobody waits for.
  final Future<void> Function(int draft) discard;
  final progress = ValueNotifier<double?>(null);
  bool _cancelled = false;

  /// The engine's handle of the new video, or null if it was cancelled.
  Future<int?> run({
    required String path,
    required Duration from,
    required Duration to,
    required VideoPlan plan,
  }) async {
    _cancelled = false;
    progress.value = 0;
    try {
      await _channel.invokeMethod<void>('start', {
        'path': path,
        'from': from.inMilliseconds,
        'to': to.inMilliseconds,
        'side': plan.side,
        'bitrate': plan.rate,
      });
      while (true) {
        await Future<void>.delayed(const Duration(milliseconds: 150));
        final state = await _channel.invokeMapMethod<String, Object?>('state');
        if (state?['finished'] == false) {
          if (!_cancelled) progress.value = state!['progress'] as double;
          continue;
        }
        final draft = (state?['draft'] as num?)?.toInt();
        if (_cancelled) {
          if (draft != null) await discard(draft);
          return null;
        }
        if (draft == null) throw const MediaFailure();
        return draft;
      }
    } on PlatformException {
      throw const MediaFailure();
    } finally {
      progress.value = null;
    }
  }

  Future<void> cancel() async {
    if (progress.value == null) return;
    _cancelled = true;
    await _channel.invokeMethod<void>('cancel');
  }
}
