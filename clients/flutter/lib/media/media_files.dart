import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/services.dart';
import 'package:path/path.dart' as path;

import '../engine/engine_service.dart';

const _audio = [
  '.m4a', '.aac', '.ogg', '.opus', '.wav', '.mp3', '.amr', //
];
const _video = [
  '.mp4', '.m4v', '.mov', '.webm', '.3gp', '.mkv', '.avi', //
];

/// The names of both clients decide what is tried; the decoder decides what a
/// file is.
bool isAudioName(String name) =>
    _audio.contains(path.extension(name).toLowerCase());

bool isVideoName(String name) =>
    _video.contains(path.extension(name).toLowerCase());

final _voice = RegExp(r'^voice_[0-9]{1,20}\.(m4a|aac|ogg|opus)$');

/// Whether a file is a voice message of either client.
bool isVoice(String name, int size) =>
    size <= 5 * 1024 * 1024 && _voice.hasMatch(name);

/// Whether a file may be decoded before the user asks to play it. Android
/// decodes in a process of its own; Windows does not, so there a file of
/// another person waits.
bool decodesUnasked({required bool outgoing}) => outgoing || Platform.isAndroid;

/// The frames of one video at a time.
class VideoFrames {
  const VideoFrames._();

  static const _channel = MethodChannel('2pchat/video_frames');
  static Future<void> _order = Future.value();

  /// Opens a video for [use]; `next` gives frames in order, or seeks to the
  /// whole frame before a time.
  static Future<T> open<T>({
    int? handle,
    String? file,
    required int side,
    required Future<T> Function(
      Duration length,
      Future<VideoFrame?> Function(int at, {bool seek}) next,
    )
    use,
  }) {
    final run = _order.then((_) async {
      try {
        final length = await _channel.invokeMethod<int>('open', {
          'handle': ?handle,
          'path': ?file,
          'side': side,
        });
        return await use(Duration(milliseconds: length ?? 0), (
          at, {
          seek = false,
        }) async {
          final frame = await _channel.invokeMapMethod<String, Object?>('next', {
            'at': at,
            'seek': seek,
          });
          return frame == null
              ? null
              : (
                  pixels: frame['data'] as Uint8List,
                  width: frame['width'] as int,
                  height: frame['height'] as int,
                );
        });
      } on PlatformException {
        throw const EngineFailure('file');
      } finally {
        await _channel.invokeMethod<void>('close').catchError((Object _) {});
      }
    });
    _order = run.then((_) {}, onError: (Object _) {});
    return run;
  }
}

/// Straight RGBA, opaque.
typedef VideoFrame = ({Uint8List pixels, int width, int height});

typedef VideoPoster = ({ui.Image image, Duration length});

/// First pictures of videos, kept while they are likely to be shown again.
class VideoPosters {
  VideoPosters(this._engine);

  final EngineService _engine;
  final _posters = <String, Future<VideoPoster?>>{};

  Future<VideoPoster?> of(String peer, String meta, {required bool outgoing}) {
    if (_posters.length > 24) _posters.clear();
    return _posters[meta] ??= _load(peer, meta, outgoing);
  }

  Future<VideoPoster?> _load(String peer, String meta, bool outgoing) async {
    int? handle;
    try {
      handle = await _engine.openMedia(peer, meta, outgoing: outgoing);
      return await VideoFrames.open(
        handle: handle,
        side: 640,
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
          return (image: await done.future, length: length);
        },
      );
    } on EngineFailure {
      return null;
    } finally {
      if (handle != null) await _engine.closeMedia(handle);
    }
  }
}
