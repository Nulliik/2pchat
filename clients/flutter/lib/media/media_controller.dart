import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

const mediaChannel = MethodChannel('2pchat/media');

/// Everything that plays or records now, so that one thing stops another and
/// locking the application stops all.
class ActiveMedia {
  const ActiveMedia._();

  static final _stops = <Object, void Function()>{};

  static void add(Object owner, void Function() stop) => _stops[owner] = stop;

  static void remove(Object owner) => _stops.remove(owner);

  static void stopOthers(Object owner) {
    for (final MapEntry(:key, value: stop) in _stops.entries.toList()) {
      if (key != owner) stop();
    }
  }

  static void stopAll() => stopOthers(const Object());
}

class MediaFailure implements Exception {
  const MediaFailure();
}

/// Plays one sound or video: a sealed file by the engine's handle, or a file
/// the user chose by its path.
class MediaController extends ChangeNotifier {
  MediaController._(
    this._id,
    this.duration,
    this.texture,
    this.width,
    this.height,
    this.quarterTurns,
  );

  static Future<MediaController> open({
    int? handle,
    String? path,
    bool video = false,
  }) async {
    try {
      final reply = await mediaChannel.invokeMapMethod<String, Object?>(
        'open',
        {'handle': ?handle, 'path': ?path, 'video': video},
      );
      return MediaController._(
        reply!['id'] as int,
        Duration(milliseconds: reply['duration'] as int),
        (reply['texture'] as num?)?.toInt(),
        (reply['width'] as int).toDouble(),
        (reply['height'] as int).toDouble(),
        ((reply['rotation'] as int?) ?? 0) ~/ 90,
      );
    } on PlatformException {
      throw const MediaFailure();
    }
  }

  final int _id;
  final Duration duration;
  final int? texture;
  final double width;
  final double height;

  /// How far the texture is to be turned clockwise to be upright.
  final int quarterTurns;
  Timer? _poll;
  bool _closed = false;
  int _playRequest = 0;
  int _seekRequest = 0;
  bool _checking = false;

  Duration position = Duration.zero;
  bool playing = false;
  bool ended = false;
  bool failed = false;
  double speed = 1;

  double get progress => duration == Duration.zero
      ? 0
      : (position.inMilliseconds / duration.inMilliseconds).clamp(0, 1);

  Future<void> _call(
    String method, [
    Map<String, Object?> arguments = const {},
  ]) async {
    if (_closed) return;
    await mediaChannel.invokeMethod<void>(method, {'id': _id, ...arguments});
  }

  Future<void> play() async {
    if (_closed) return;
    final request = ++_playRequest;
    ActiveMedia.add(this, pause);
    ActiveMedia.stopOthers(this);
    if (ended) await seek(Duration.zero);
    if (request != _playRequest) return;
    await _call('play');
    if (request != _playRequest) return;
    await _call('speed', {'speed': speed});
    if (request != _playRequest) return;
    playing = true;
    ended = false;
    _poll ??= Timer.periodic(
      const Duration(milliseconds: 100),
      (_) => unawaited(_refresh()),
    );
    notifyListeners();
  }

  Future<void> pause() async {
    if (_closed) return;
    _playRequest++;
    ActiveMedia.remove(this);
    // At once: an answer on its way must not move the position again.
    playing = false;
    _stopPolling();
    notifyListeners();
    await _call('pause');
  }

  Future<void> toggle() => playing ? pause() : play();

  Future<void> seek(Duration to) async {
    if (_closed) return;
    _seekRequest++;
    final at = to < Duration.zero
        ? Duration.zero
        : to > duration
        ? duration
        : to;
    position = at;
    ended = false;
    notifyListeners();
    await _call('seek', {'at': at.inMilliseconds});
  }

  Future<void> setSpeed(double value) async {
    if (_closed) return;
    speed = value;
    notifyListeners();
    if (playing) await _call('speed', {'speed': value});
  }

  Future<void> setMuted(bool muted) =>
      _call('volume', {'volume': muted ? 0.0 : 1.0});

  Future<void> _refresh() async {
    if (_closed || !playing || _checking) return;
    final request = _playRequest;
    final seek = _seekRequest;
    _checking = true;
    Map<String, Object?>? state;
    try {
      state = await mediaChannel.invokeMapMethod<String, Object?>('state', {
        'id': _id,
      });
    } on PlatformException {
      // A native player may have gone away during a lifecycle transition.
    } finally {
      _checking = false;
    }
    if (_closed ||
        !playing ||
        request != _playRequest ||
        seek != _seekRequest) {
      return;
    }
    if (state == null) {
      failed = true;
      playing = false;
      ActiveMedia.remove(this);
      _stopPolling();
      notifyListeners();
      return;
    }
    position = Duration(milliseconds: state['position'] as int);
    failed = state['failed'] == true;
    if (state['ended'] == true || failed) {
      ended = !failed;
      if (ended) position = duration;
      playing = false;
      ActiveMedia.remove(this);
      _stopPolling();
    }
    notifyListeners();
  }

  void _stopPolling() {
    _poll?.cancel();
    _poll = null;
  }

  @override
  void dispose() {
    if (_closed) return;
    _playRequest++;
    playing = false;
    _stopPolling();
    ActiveMedia.remove(this);
    unawaited(_call('close').catchError((Object _) {}));
    _closed = true;
    super.dispose();
  }
}

/// `1:05`, or `1:02:03`.
String clockText(Duration time) {
  final seconds = time.inSeconds;
  String two(int value) => value.toString().padLeft(2, '0');
  return seconds >= 3600
      ? '${seconds ~/ 3600}:${two(seconds ~/ 60 % 60)}:${two(seconds % 60)}'
      : '${seconds ~/ 60}:${two(seconds % 60)}';
}
