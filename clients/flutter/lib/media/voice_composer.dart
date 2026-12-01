import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../l10n/app_localizations.dart';
import '../messenger/messenger_hub.dart';
import 'media_controller.dart';
import 'voice.dart';
import 'voice_message.dart';

enum VoicePhase {
  idle,

  /// The button is held; letting go sends.
  held,

  /// Recording goes on without holding.
  locked,

  /// Being sealed.
  sealing,

  /// Recorded; may be heard before it is sent.
  ready,
}

/// Recording a voice message for one conversation.
class VoiceComposer extends ChangeNotifier {
  VoiceComposer(this.hub, this.peer) {
    recorder
      ..addListener(_onRecorder)
      ..onEnded = () => unawaited(stop());
  }

  final MessengerHub hub;
  final String peer;
  final recorder = VoiceRecorder();
  VoicePhase _phase = VoicePhase.idle;
  VoiceDraft? _draft;

  VoicePhase get phase => _phase;
  VoiceDraft? get draft => _draft;

  void _set(VoicePhase phase) {
    _phase = phase;
    notifyListeners();
  }

  void _onRecorder() {
    // Stopped from outside, for example by the application lock.
    if (!recorder.recording &&
        (_phase == VoicePhase.held || _phase == VoicePhase.locked)) {
      _phase = VoicePhase.idle;
    }
    notifyListeners();
  }

  Future<void> start({required bool held}) async {
    if (_phase != VoicePhase.idle) return;
    _set(held ? VoicePhase.held : VoicePhase.locked);
    try {
      await recorder.start();
      unawaited(HapticFeedback.selectionClick());
      // The finger was lifted while the system asked for permission.
      if (_phase == VoicePhase.idle) await recorder.cancel();
    } catch (_) {
      _set(VoicePhase.idle);
      rethrow;
    }
  }

  void lock() {
    if (_phase == VoicePhase.held) _set(VoicePhase.locked);
  }

  Future<void> cancel() async {
    final draft = _draft;
    _draft = null;
    _set(VoicePhase.idle);
    await recorder.cancel();
    if (draft != null) {
      await hub.voice.stop();
      await hub.discardVoice(peer, draft);
    }
  }

  /// Ends recording so that it can be heard first. False if it was too short.
  Future<bool> stop() async {
    if (_phase != VoicePhase.held && _phase != VoicePhase.locked) return true;
    if (!recorder.recording) {
      // The system still asks whether the microphone may be used.
      _set(VoicePhase.idle);
      return true;
    }
    _phase = VoicePhase.sealing;
    try {
      final draft = await recorder.stop(hub.engine, MessengerHub.newMessageId());
      if (draft == null) {
        _set(VoicePhase.idle);
        return false;
      }
      _draft = draft;
      hub.voice.remember(draft);
      _set(VoicePhase.ready);
      return true;
    } catch (_) {
      _set(VoicePhase.idle);
      rethrow;
    }
  }

  /// Sends what was recorded. False if it was too short.
  Future<bool> send() async {
    if (!await stop()) return false;
    final draft = _draft;
    if (draft == null) return true;
    if (hub.voice.isCurrent(draft.meta)) await hub.voice.stop();
    _draft = null;
    _set(VoicePhase.idle);
    await hub.sendVoice(peer, draft);
    return true;
  }

  /// Leaves the conversation: nothing half recorded stays.
  Future<void> close() async {
    await cancel().catchError((Object _) {});
    dispose();
  }

  @override
  void dispose() {
    recorder
      ..removeListener(_onRecorder)
      ..dispose();
    super.dispose();
  }
}

/// Holds to record and sends on letting go; slides left to cancel and up to go
/// on without holding. A tap records without holding at once.
class VoiceButton extends StatefulWidget {
  const VoiceButton({
    super.key,
    required this.composer,
    required this.onSend,
    required this.onError,
    required this.onShort,
  });

  final VoiceComposer composer;
  final Future<bool> Function() onSend;
  final void Function(Object error) onError;
  final VoidCallback onShort;

  @override
  State<VoiceButton> createState() => _VoiceButtonState();
}

class _VoiceButtonState extends State<VoiceButton> {
  VoiceComposer get _composer => widget.composer;
  Offset _slide = Offset.zero;

  Future<void> _run(Future<void> Function() action) async {
    try {
      await action();
    } catch (error) {
      if (mounted) widget.onError(error);
    }
  }

  Future<void> _send() => _run(() async {
    if (!await widget.onSend() && mounted) widget.onShort();
  });

  void _move(LongPressMoveUpdateDetails details) {
    if (_composer.phase != VoicePhase.held) return;
    setState(() => _slide = details.localOffsetFromOrigin);
    if (_slide.dx < -100) {
      setState(() => _slide = Offset.zero);
      unawaited(HapticFeedback.mediumImpact());
      unawaited(_run(_composer.cancel));
    } else if (_slide.dy < -70) {
      setState(() => _slide = Offset.zero);
      unawaited(HapticFeedback.mediumImpact());
      _composer.lock();
    }
  }

  void _release() {
    setState(() => _slide = Offset.zero);
    if (_composer.phase == VoicePhase.held) unawaited(_send());
  }

  @override
  Widget build(BuildContext context) {
    final strings = AppLocalizations.of(context);
    final colors = Theme.of(context).colorScheme;
    return ListenableBuilder(
      listenable: _composer,
      builder: (context, _) {
        final phase = _composer.phase;
        final send = phase == VoicePhase.locked || phase == VoicePhase.ready;
        final held = phase == VoicePhase.held;
        void tap() => send
            ? unawaited(_send())
            : unawaited(_run(() => _composer.start(held: false)));
        return Semantics(
          button: true,
          label: send ? strings.peerSend : strings.voiceRecord,
          onTap: phase == VoicePhase.sealing ? null : tap,
          excludeSemantics: true,
          child: Tooltip(
            message: send ? strings.peerSend : strings.voiceRecord,
            triggerMode: TooltipTriggerMode.manual,
            child: RawGestureDetector(
              gestures: {
                LongPressGestureRecognizer:
                    GestureRecognizerFactoryWithHandlers<
                      LongPressGestureRecognizer
                    >(
                      () => LongPressGestureRecognizer(
                        duration: const Duration(milliseconds: 220),
                      ),
                      (recognizer) => recognizer
                        ..onLongPressStart = (_) {
                          if (_composer.phase == VoicePhase.idle) {
                            unawaited(_run(() => _composer.start(held: true)));
                          }
                        }
                        ..onLongPressMoveUpdate = _move
                        ..onLongPressEnd = ((_) => _release())
                        ..onLongPressCancel = _release,
                    ),
                TapGestureRecognizer:
                    GestureRecognizerFactoryWithHandlers<TapGestureRecognizer>(
                      TapGestureRecognizer.new,
                      (recognizer) => recognizer.onTap =
                          phase == VoicePhase.sealing ? null : tap,
                    ),
              },
              child: Transform.translate(
                offset: held
                    ? Offset(_slide.dx.clamp(-100, 0), _slide.dy.clamp(-70, 0))
                    : Offset.zero,
                child: AnimatedScale(
                  scale: held ? 1.35 : 1,
                  duration: const Duration(milliseconds: 150),
                  child: Container(
                    key: const ValueKey('voice-button'),
                    width: 48,
                    height: 48,
                    decoration: BoxDecoration(
                      color: held ? colors.error : colors.primary,
                      shape: BoxShape.circle,
                    ),
                    child: phase == VoicePhase.sealing
                        ? Padding(
                            padding: const EdgeInsets.all(14),
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: colors.onPrimary,
                            ),
                          )
                        : Icon(
                            send
                                ? Icons.arrow_upward_rounded
                                : Icons.mic_rounded,
                            color: held ? colors.onError : colors.onPrimary,
                          ),
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

/// What stands in place of the text field while a voice message is made.
class VoicePanel extends StatelessWidget {
  const VoicePanel({super.key, required this.composer, required this.onError});

  final VoiceComposer composer;
  final void Function(Object error) onError;

  Future<void> _run(Future<void> Function() action) async {
    try {
      await action();
    } catch (error) {
      onError(error);
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([composer, composer.hub.voice]),
    builder: (context, _) {
      final strings = AppLocalizations.of(context);
      final theme = Theme.of(context);
      final colors = theme.colorScheme;
      final draft = composer.draft;
      final ready = composer.phase == VoicePhase.ready && draft != null;
      final held = composer.phase == VoicePhase.held;
      final voice = composer.hub.voice;
      final clock = Text(
        clockText(ready ? draft.levels.length : composer.recorder.length),
        style: theme.textTheme.titleMedium?.copyWith(
          fontFeatures: const [FontFeature.tabularFigures()],
        ),
      );
      return Container(
        height: 56,
        padding: const EdgeInsets.symmetric(horizontal: 8),
        decoration: BoxDecoration(
          color: colors.surfaceContainerHigh,
          borderRadius: BorderRadius.circular(28),
        ),
        child: Row(
          children: [
            if (!held)
              IconButton(
                key: const ValueKey('voice-discard'),
                tooltip: strings.voiceDiscard,
                onPressed: () => _run(composer.cancel),
                icon: Icon(Icons.delete_outline_rounded, color: colors.error),
              ),
            if (!ready) ...[
              const SizedBox(width: 8),
              const _Pulse(),
            ] else
              IconButton(
                key: const ValueKey('voice-listen'),
                tooltip: voice.isPlaying(draft.meta)
                    ? strings.mediaPause
                    : strings.mediaPlay,
                onPressed: () => _run(
                  () => voice.toggle(composer.peer, draft.meta, outgoing: true),
                ),
                icon: Icon(
                  voice.isPlaying(draft.meta)
                      ? Icons.pause_rounded
                      : Icons.play_arrow_rounded,
                ),
              ),
            const SizedBox(width: 8),
            clock,
            const SizedBox(width: 12),
            Expanded(
              child: held
                  ? Text(
                      strings.voiceHoldHint,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall,
                    )
                  : VoiceBars(
                      bars: ready
                          ? voiceBars(draft.levels.levels, 36)
                          : _live(composer.recorder.recent, 36),
                      progress: ready ? voice.progress(draft.meta) : 1,
                      color: ready ? colors.primary : colors.error,
                      label: strings.voice,
                      onSeek: ready && voice.isCurrent(draft.meta)
                          ? (share) => voice.seek(draft.meta, share)
                          : null,
                    ),
            ),
            if (composer.phase == VoicePhase.locked)
              IconButton(
                key: const ValueKey('voice-stop'),
                tooltip: strings.voiceListen,
                onPressed: () => _run(composer.stop),
                icon: const Icon(Icons.stop_rounded),
              ),
          ],
        ),
      );
    },
  );

  /// The newest values on the right.
  static List<double> _live(List<int> recent, int count) => [
    for (var i = recent.length - count; i < recent.length; i++)
      i < 0 ? 0 : (recent[i] / 160).clamp(0.0, 1.0),
  ];
}

class _Pulse extends StatefulWidget {
  const _Pulse();

  @override
  State<_Pulse> createState() => _PulseState();
}

class _PulseState extends State<_Pulse> with SingleTickerProviderStateMixin {
  late final _blink = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 700),
  )..repeat(reverse: true);

  @override
  void dispose() {
    _blink.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => FadeTransition(
    opacity: Tween(begin: .25, end: 1.0).animate(_blink),
    child: Icon(
      Icons.circle,
      size: 14,
      color: Theme.of(context).colorScheme.error,
    ),
  );
}
