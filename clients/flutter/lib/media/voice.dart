import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../engine/engine_service.dart';
import 'media_controller.dart';

/// The loudness of each 50 ms, and the length.
typedef VoiceLevels = ({Uint8List levels, Duration length});

/// A recording that is sealed already and may be sent as message [id].
typedef VoiceDraft = ({String id, String meta, VoiceLevels levels});

/// [count] bars between 0 and 1 of a recording's loudness.
List<double> voiceBars(Uint8List levels, int count) {
  if (levels.isEmpty || count < 1) return List.filled(math.max(0, count), 0);
  final top = math.max(24, levels.reduce(math.max));
  return [
    for (var i = 0; i < count; i++)
      () {
        final start = i * levels.length ~/ count;
        final end = math.max(start + 1, (i + 1) * levels.length ~/ count);
        var peak = 0;
        for (var at = start; at < math.min(end, levels.length); at++) {
          peak = math.max(peak, levels[at]);
        }
        // Loudness is heard on a curve.
        return math.sqrt(peak / top);
      }(),
  ];
}

class MicrophoneDenied implements Exception {
  const MicrophoneDenied();
}

/// Speech could not be turned into text.
class DictationFailed implements Exception {
  const DictationFailed();
}

/// The model of a language has to be downloaded first.
class SpeechPackMissing implements Exception {
  const SpeechPackMissing(this.pack);

  final Map<Object?, Object?> pack;
}

Exception _speechFailure(PlatformException error) =>
    error.code == 'asrPack' && error.details is Map
    ? SpeechPackMissing(error.details as Map)
    : const DictationFailed();

/// Records speech into memory.
class VoiceRecorder extends ChangeNotifier {
  static const maxLength = Duration(minutes: 10);
  static const _minLength = Duration(milliseconds: 700);

  Timer? _poll;
  bool _recording = false;
  bool _starting = false;
  bool _held = false;

  bool get recording => _recording;
  Duration length = Duration.zero;

  /// What was dictated so far; the last words may still change.
  String text = '';

  /// The newest loudness values, 0 to 255, for the moving bars.
  final recent = <int>[];

  /// Called when recording ends by itself: at the limit or with the microphone.
  void Function()? onEnded;

  Future<void> start() async {
    if (_recording || _starting) return;
    _starting = true;
    try {
      if (await mediaChannel.invokeMethod<bool>('microphone') != true) {
        throw const MicrophoneDenied();
      }
      ActiveMedia.stopOthers(this);
      await mediaChannel.invokeMethod<void>('recordStart');
    } on PlatformException {
      throw const MicrophoneDenied();
    } finally {
      _starting = false;
    }
    ActiveMedia.add(this, () => unawaited(cancel()));
    length = Duration.zero;
    text = '';
    recent.clear();
    _recording = true;
    _poll = Timer.periodic(
      const Duration(milliseconds: 80),
      (_) => unawaited(_refresh()),
    );
    notifyListeners();
  }

  Future<void> _refresh() async {
    final state = await mediaChannel.invokeMapMethod<String, Object?>(
      'recordState',
    );
    if (!_recording || state == null) return;
    length = Duration(milliseconds: (state['millis'] as num).toInt());
    recent.add(state['level'] as int);
    if (recent.length > 120) recent.removeAt(0);
    text = state['text'] as String? ?? '';
    notifyListeners();
    if (state['failed'] == true || length >= maxLength) onEnded?.call();
  }

  void _end() {
    _recording = false;
    _poll?.cancel();
    _poll = null;
    ActiveMedia.remove(this);
    notifyListeners();
  }

  Future<void> cancel() async {
    if (!_recording && !_held) return;
    _held = false;
    _end();
    await mediaChannel.invokeMethod<void>('recordCancel');
  }

  /// Turns the recording into words from its beginning on, on the device.
  /// Again with another [language], it hears all of it anew.
  Future<void> dictate(String language) async {
    try {
      await mediaChannel.invokeMethod<void>('dictate', {'language': language});
    } on PlatformException catch (error) {
      throw _speechFailure(error);
    }
  }

  /// Turns the microphone off and keeps what was said, in memory, until it is
  /// dictated or cancelled.
  Future<void> hold() async {
    if (_held) return;
    _held = true;
    _end();
    await mediaChannel.invokeMethod<void>('recordHold');
  }

  /// Ends a dictation; returns all of its words. What was said is kept if the
  /// model of the language is missing.
  Future<String> finishDictation() async {
    _held = false;
    _end();
    try {
      return await mediaChannel.invokeMethod<String>('dictateStop') ?? '';
    } on PlatformException catch (error) {
      final failure = _speechFailure(error);
      _held = failure is SpeechPackMissing;
      throw failure;
    }
  }

  /// Ends and seals the recording; null if it was too short.
  Future<VoiceDraft?> stop(EngineService engine, String id) async {
    if (!_recording) return null;
    final tooShort = length < _minLength;
    _end();
    if (tooShort) {
      await mediaChannel.invokeMethod<void>('recordCancel');
      return null;
    }
    final reply = await mediaChannel.invokeMapMethod<String, Object?>(
      'recordStop',
    );
    if (reply == null) throw const MediaFailure();
    final m4a = await engine.muxVoice(
      config: reply['config'] as Uint8List,
      rate: reply['rate'] as int,
      data: reply['data'] as Uint8List,
      sizes: (reply['sizes'] as List).cast<int>(),
    );
    return (
      id: id,
      meta: await engine.prepareData(
        m4a,
        'voice_${DateTime.now().millisecondsSinceEpoch}.m4a',
        id,
      ),
      levels: (
        levels: reply['levels'] as Uint8List,
        length: Duration(milliseconds: (reply['millis'] as num).toInt()),
      ),
    );
  }

  @override
  void dispose() {
    unawaited(cancel().catchError((Object _) {}));
    super.dispose();
  }
}

/// Whether this system has the recognizer of speech.
final bool recognizesSpeech = Platform.isAndroid || Platform.isWindows;

enum TranscriptProblem { speech, download, route }

/// What is known and shown of the text of one voice message.
class VoiceTranscript {
  bool _cleared = false;
  bool get cleared => _cleared;

  String? text;
  bool expanded = false;
  bool working = false;
  TranscriptProblem? problem;

  /// The chosen language; null detects it.
  String? language;

  /// The pack that is being downloaded, and its size.
  ({String name, int bytes})? pack;

  /// The pack whose download the user confirmed and that did not arrive.
  Map<Object?, Object?>? pending;
}

/// Plays voice messages of the application, one at a time.
class VoicePlayback extends ChangeNotifier {
  VoicePlayback(this._engine, {this.hideAddress});
  final bool Function()? hideAddress;
  final _downloads = <String, Future<void>>{};
  final _done = <String, int>{};

  // A download can outlive the chat bubble or settings page that started it.
  Map<String, Future<void>> get pendingDownloads =>
      Map.unmodifiable(_downloads);

  Future<void> removePack(String name) async {
    if (_downloads.containsKey(name)) throw const MediaFailure();
    await mediaChannel.invokeMethod<void>('speechDelete', {'name': name});
  }

  /// Downloads a language pack. A failure is an [EngineFailure]: 'route',
  /// 'speech_canceled' or 'speech_download'.
  Future<void> downloadPack(String name, String path) =>
      _downloads.putIfAbsent(name, () async {
        final timer = Timer.periodic(const Duration(milliseconds: 400), (
          _,
        ) async {
          try {
            final done = await _engine.speechPackProgress(name);
            if (!_downloads.containsKey(name)) return;
            _done[name] = done;
            transcriptChanged();
          } on EngineFailure {
            // It closes.
          }
        });
        try {
          await _engine.downloadSpeechPack(
            name,
            path,
            tor: hideAddress?.call() ?? true,
          );
        } finally {
          timer.cancel();
          _downloads.remove(name);
          _done.remove(name);
        }
      });

  /// How many bytes of a pack are here while it arrives.
  int packDone(String name) => _done[name] ?? 0;

  Future<void> cancelPack(String name) => _engine.cancelSpeechPack(name);

  static const _maxTranscripts = 200;
  final _transcripts = <(String, String, bool), VoiceTranscript>{};
  bool _disposed = false;

  // Invalidate outstanding recognitions as well as visible and offscreen text.
  // A native decoder may still finish after a lock and rapid unlock.
  int _generation = 0;
  void clearTranscripts() {
    _generation++;
    _jobs.clear();
    for (final item in _transcripts.values) {
      item
        .._cleared = true
        ..text = null
        ..language = null
        ..pending = null
        ..problem = null
        ..pack = null
        ..expanded = false
        ..working = false;
    }
    _transcripts.clear();
    transcriptChanged();
  }

  /// The text of a message. It outlives the bubble until the app locks.
  VoiceTranscript transcript(
    String peer,
    String meta, {
    required bool outgoing,
  }) {
    final key = (peer, meta, outgoing);
    final kept = _transcripts.remove(key) ?? VoiceTranscript();
    _transcripts[key] = kept;
    if (_transcripts.length > _maxTranscripts) {
      for (final MapEntry(:key, :value) in _transcripts.entries) {
        if (value.working || identical(value, kept)) continue;
        _transcripts.remove(key);
        break;
      }
    }
    return kept;
  }

  void transcriptChanged() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    clearTranscripts();
    super.dispose();
  }

  final EngineService _engine;
  final _levels = <String, Future<VoiceLevels?>>{};
  Future<void> _order = Future.value();
  MediaController? _player;
  int? _handle;
  String? _current;
  int _opens = 0;
  double _speed = 1;

  static const speeds = [1.0, 1.5, 2.0];

  /// Called with the metadata of a message that was heard to its end.
  void Function(String meta)? onHeard;

  double get speed => _speed;

  bool isCurrent(String meta) => _current == meta;
  bool isPlaying(String meta) => isCurrent(meta) && (_player?.playing ?? false);
  double progress(String meta) => isCurrent(meta) ? _player?.progress ?? 0 : 0;
  Duration? position(String meta) => isCurrent(meta) ? _player?.position : null;
  Duration? length(String meta) => isCurrent(meta) ? _player?.duration : null;

  /// Plays a message, or pauses the one that plays.
  Future<void> toggle(
    String peer,
    String meta, {
    required bool outgoing,
  }) async {
    if (isCurrent(meta) && _player != null) {
      await _player!.toggle();
      return;
    }
    await stop();
    final run = ++_opens;
    _current = meta;
    notifyListeners();
    int? handle;
    try {
      handle = await _engine.openMedia(peer, meta, outgoing: outgoing);
      final player = await MediaController.open(handle: handle);
      if (run != _opens) {
        player.dispose();
        await _engine.closeMedia(handle);
        return;
      }
      _handle = handle;
      _player = player
        ..speed = _speed
        ..addListener(_onPlayer);
      await player.play();
    } catch (_) {
      if (handle != null && handle != _handle) await _engine.closeMedia(handle);
      if (run == _opens) await stop();
      throw const MediaFailure();
    }
  }

  void _onPlayer() {
    notifyListeners();
    final player = _player;
    final meta = _current;
    if (player == null || meta == null || !player.ended) return;
    player.removeListener(_onPlayer);
    // Not while it tells its listeners.
    Timer.run(() {
      if (isCurrent(meta)) unawaited(stop().then((_) => onHeard?.call(meta)));
    });
  }

  Future<void> seek(String meta, double share) async {
    final player = _player;
    if (!isCurrent(meta) || player == null) return;
    await player.seek(player.duration * share.clamp(0, 1));
  }

  Future<void> nextSpeed() async {
    _speed = speeds[(speeds.indexOf(_speed) + 1) % speeds.length];
    notifyListeners();
    await _player?.setSpeed(_speed);
  }

  Future<void> stop() async {
    _opens++;
    final player = _player;
    final handle = _handle;
    _player = null;
    _handle = null;
    _current = null;
    player
      ?..removeListener(_onPlayer)
      ..dispose();
    notifyListeners();
    if (handle != null) await _engine.closeMedia(handle);
  }

  // Share an in-flight job if scrolling recreates its bubble. The text stays in
  // memory only, see [transcript]. No history or search index entry.
  final _jobs = <(String, String, bool, String?), Future<String>>{};

  Future<String> transcribe(
    String peer,
    String meta, {
    required bool outgoing,
    String? language,
  }) {
    final generation = _generation;
    final key = (peer, meta, outgoing, language);
    return _jobs.putIfAbsent(key, () async {
      try {
        final handle = await _engine.openMedia(peer, meta, outgoing: outgoing);
        try {
          if (generation != _generation) throw const MediaFailure();
          final text = await mediaChannel.invokeMethod<String>('transcribe', {
            'handle': handle,
            'language': ?language,
          });
          if (text == null || generation != _generation) {
            throw const MediaFailure();
          }
          return text.trim();
        } finally {
          await _engine.closeMedia(handle);
        }
      } finally {
        if (generation == _generation) _jobs.remove(key);
      }
    });
  }

  /// Remembers what is known of a recording made here.
  void remember(VoiceDraft draft) =>
      _levels[draft.meta] = Future.value(draft.levels);

  /// The loudness of a message, decoded once.
  Future<VoiceLevels?> levels(
    String peer,
    String meta, {
    required bool outgoing,
  }) {
    if (_levels.length > 200) _levels.clear();
    return _levels[meta] ??= () {
      final run = _order.then((_) => _decode(peer, meta, outgoing));
      _order = run.then((_) {});
      return run;
    }();
  }

  Future<VoiceLevels?> _decode(String peer, String meta, bool outgoing) async {
    int? handle;
    try {
      handle = await _engine.openMedia(peer, meta, outgoing: outgoing);
      final reply = await mediaChannel.invokeMapMethod<String, Object?>(
        'levels',
        {'handle': handle},
      );
      return (
        levels: reply!['levels'] as Uint8List,
        length: Duration(milliseconds: (reply['millis'] as num).toInt()),
      );
    } on EngineFailure {
      return null;
    } on PlatformException {
      return null;
    } finally {
      if (handle != null) await _engine.closeMedia(handle);
    }
  }
}
