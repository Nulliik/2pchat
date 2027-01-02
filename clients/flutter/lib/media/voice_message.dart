import 'dart:math' as math;

import 'package:flutter/services.dart'
    show Clipboard, ClipboardData, PlatformException;
import 'package:material_ui/material_ui.dart';

import '../engine/engine_native.dart' show EngineFailure;
import '../l10n/app_localizations.dart';
import 'media_controller.dart';
import 'media_files.dart';
import 'voice.dart';

/// Shows the transcription where there is no recognizer, for tests.
@visibleForTesting
bool debugTranscribeAnywhere = false;

enum _PackAnswer { download, other }

String _megabytes(int bytes) => (bytes / 1000000).toStringAsFixed(1);

/// Plays a sound inside a conversation, with its real loudness.
class VoiceMessage extends StatefulWidget {
  const VoiceMessage({
    super.key,
    required this.playback,
    required this.peer,
    required this.meta,
    required this.outgoing,
    this.name,
    this.onFailed,
  });

  final VoicePlayback playback;
  final String peer;
  final String meta;
  final bool outgoing;

  /// Shown for sounds that are not voice messages.
  final String? name;
  final VoidCallback? onFailed;

  @override
  State<VoiceMessage> createState() => _VoiceMessageState();
}

class _VoiceMessageState extends State<VoiceMessage> {
  VoiceLevels? _levels;
  bool _asked = false;

  VoiceTranscript get _transcript => widget.playback.transcript(
    widget.peer,
    widget.meta,
    outgoing: widget.outgoing,
  );

  Future<void> _chooseLanguage() async {
    final transcript = _transcript;
    if (transcript.working) return;
    final code = await _pickLanguage(transcript.language);
    if (!mounted || code == null || transcript.cleared || transcript.working) {
      return;
    }
    transcript
      ..language = code.isEmpty ? null : code
      ..pending = null
      ..text = null;
    await _transcribe(transcript);
  }

  /// Asks for a language: its code, '' to detect it, or null.
  Future<String?> _pickLanguage(String? chosen) async {
    final strings = AppLocalizations.of(context);
    final languages = await mediaChannel.invokeMapMethod<String, String>(
      'speechLanguages',
    );
    final ready = await mediaChannel.invokeListMethod<String>('speechReady');
    if (!mounted || languages == null || ready == null) return null;
    int order(String code) => ready.contains(code) ? 0 : 1;
    final codes = languages.keys.toList()
      ..sort((a, b) {
        final first = order(a).compareTo(order(b));
        return first != 0 ? first : languages[a]!.compareTo(languages[b]!);
      });
    codes.insert(0, '');
    return showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(strings.voiceLanguage),
        content: SizedBox(
          width: 320,
          height: 400,
          child: ListView.builder(
            itemCount: codes.length,
            itemBuilder: (context, i) {
              final code = codes[i];
              return ListTile(
                key: ValueKey('speech-$code'),
                title: Text(languages[code] ?? strings.voiceAuto),
                subtitle: ready.contains(code)
                    ? Text(strings.voicePackInstalled)
                    : null,
                selected: code == (chosen ?? ''),
                onTap: () => Navigator.pop(context, code),
              );
            },
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(strings.cancel),
          ),
        ],
      ),
    );
  }

  Future<_PackAnswer?> _confirmPack(Map<Object?, Object?> pack) {
    final strings = AppLocalizations.of(context);
    final text = [
      "${strings.voiceLanguage} — ${pack['title']}",
      if (pack['unsure'] == true) strings.voicePackUnsure,
      "${pack['languages']} · ${_megabytes(pack['bytes'] as int)} MB",
      strings.voicePackPrivacy,
      strings.voicePackLicense,
    ].join('\n\n');
    return showDialog<_PackAnswer>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(strings.voicePack),
        content: SingleChildScrollView(child: Text(text)),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(strings.cancel),
          ),
          TextButton(
            key: const ValueKey('speech-other'),
            onPressed: () => Navigator.pop(context, _PackAnswer.other),
            child: Text(strings.voicePackOther),
          ),
          FilledButton(
            key: const ValueKey('speech-download'),
            onPressed: () => Navigator.pop(context, _PackAnswer.download),
            child: Text(strings.groupDownload),
          ),
        ],
      ),
    );
  }

  Future<void> _toggleTranscript() async {
    final transcript = _transcript;
    if (transcript.working || transcript.text != null) {
      transcript.expanded = !transcript.expanded;
      widget.playback.transcriptChanged();
      return;
    }
    await _transcribe(transcript);
  }

  /// Goes on without this bubble, unless the user must be asked.
  Future<void> _transcribe(VoiceTranscript transcript) async {
    final VoiceMessage(:playback, :peer, :meta, :outgoing) = widget;
    transcript
      ..expanded = true
      ..working = true
      ..problem = null;
    playback.transcriptChanged();

    Future<void> download(Map<Object?, Object?> pack) async {
      final name = pack['name'] as String;
      transcript
        ..pending = pack
        ..pack = (name: name, bytes: pack['bytes'] as int);
      playback.transcriptChanged();
      await playback.downloadPack(name, pack['path'] as String);
      transcript
        ..pending = null
        ..pack = null;
      playback.transcriptChanged();
    }

    void leave() => transcript
      ..expanded = false
      ..pending = null
      ..language = null;

    try {
      var code = transcript.language;
      if (transcript.pending case final pack?) {
        await download(pack);
        code = pack['code'] as String;
      }
      while (!transcript.cleared && transcript.text == null) {
        try {
          final result = await playback.transcribe(
            peer,
            meta,
            outgoing: outgoing,
            language: code,
          );
          if (transcript.cleared) return;
          transcript.text = result;
        } on PlatformException catch (error) {
          if (error.code != 'asrPack') rethrow;
          if (!mounted || !transcript.expanded) {
            transcript.expanded = false;
            return;
          }
          final pack = error.details as Map<Object?, Object?>;
          final answer = await _confirmPack(pack);
          if (transcript.cleared) return;
          switch (answer) {
            case null:
              return leave();
            case _PackAnswer.download:
              await download(pack);
              code = pack['code'] as String;
            case _PackAnswer.other:
              final chosen = mounted ? await _pickLanguage(code) : null;
              if (transcript.cleared || chosen == null) return leave();
              code = chosen.isEmpty ? null : chosen;
              transcript.language = code;
          }
        }
      }
    } on EngineFailure catch (failure) {
      if (failure.code == 'speech_canceled') {
        leave();
      } else {
        transcript.problem = transcript.pack == null
            ? TranscriptProblem.speech
            : failure.code == 'route'
            ? TranscriptProblem.route
            : TranscriptProblem.download;
      }
    } catch (_) {
      transcript.problem = TranscriptProblem.speech;
    } finally {
      transcript
        ..working = false
        ..pack = null;
      playback.transcriptChanged();
    }
  }

  String _problemText(AppLocalizations strings, TranscriptProblem problem) =>
      switch (problem) {
        TranscriptProblem.speech => strings.voiceRetry,
        TranscriptProblem.download => strings.voicePackFailed,
        TranscriptProblem.route => strings.voicePackNoRoute,
      };

  Widget _transcriptView(
    VoiceTranscript transcript,
    ThemeData theme,
    Color accent,
  ) {
    final strings = AppLocalizations.of(context);
    if (transcript.working) {
      final pack = transcript.pack;
      final done = pack == null ? 0 : widget.playback.packDone(pack.name);
      return Row(
        children: [
          SizedBox.square(
            dimension: 15,
            child: CircularProgressIndicator(
              strokeWidth: 2,
              color: accent,
              value: pack == null || done == 0 ? null : done / pack.bytes,
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              pack == null
                  ? strings.voiceTranscribing
                  : '${strings.voiceDownloading} '
                        '${_megabytes(done)} / ${_megabytes(pack.bytes)} MB',
            ),
          ),
          if (pack != null)
            IconButton(
              key: const ValueKey('speech-cancel'),
              tooltip: strings.cancel,
              color: accent,
              onPressed: () => widget.playback.cancelPack(pack.name),
              icon: const Icon(Icons.close_rounded),
            ),
        ],
      );
    }
    if (transcript.problem case final problem?) {
      return TextButton(
        onPressed: _toggleTranscript,
        child: Text(_problemText(strings, problem)),
      );
    }
    final text = transcript.text ?? '';
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(
          child: Text(
            text.isEmpty ? strings.voiceNoSpeech : text,
            key: const ValueKey('voice-transcript'),
            style: theme.textTheme.bodyLarge?.copyWith(
              color: widget.outgoing
                  ? theme.colorScheme.onPrimaryContainer
                  : theme.colorScheme.onSurface,
            ),
          ),
        ),
        if (text.isNotEmpty)
          IconButton(
            key: const ValueKey('voice-copy'),
            tooltip: strings.copy,
            color: accent,
            iconSize: 18,
            onPressed: () => Clipboard.setData(ClipboardData(text: text)),
            icon: const Icon(Icons.copy_rounded),
          ),
      ],
    );
  }

  @override
  void initState() {
    super.initState();
    if (decodesUnasked(outgoing: widget.outgoing)) _load();
  }

  Future<void> _load() async {
    if (_asked) return;
    _asked = true;
    final levels = await widget.playback.levels(
      widget.peer,
      widget.meta,
      outgoing: widget.outgoing,
    );
    if (mounted) setState(() => _levels = levels);
  }

  Future<void> _toggle() async {
    try {
      await widget.playback.toggle(
        widget.peer,
        widget.meta,
        outgoing: widget.outgoing,
      );
      await _load();
    } on MediaFailure {
      if (mounted) widget.onFailed?.call();
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.playback,
    builder: (context, _) {
      final strings = AppLocalizations.of(context);
      final theme = Theme.of(context);
      final colors = theme.colorScheme;
      final playback = widget.playback;
      final meta = widget.meta;
      final current = playback.isCurrent(meta);
      final playing = playback.isPlaying(meta);
      final length = playback.length(meta) ?? _levels?.length;
      final shown = current ? playback.position(meta) ?? length : length;
      final accent = widget.outgoing
          ? colors.onPrimaryContainer
          : colors.primary;
      final canTranscribe =
          (recognizesSpeech || debugTranscribeAnywhere) && widget.name == null;
      final transcript = canTranscribe ? _transcript : null;
      return SizedBox(
        width: 280,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            if (widget.name case final name?)
              Padding(
                padding: const EdgeInsets.only(bottom: 4),
                child: Text(name, maxLines: 1, overflow: TextOverflow.ellipsis),
              ),
            Row(
              children: [
                IconButton.filled(
                  tooltip: playing ? strings.mediaPause : strings.mediaPlay,
                  style: IconButton.styleFrom(
                    backgroundColor: accent,
                    foregroundColor: widget.outgoing
                        ? colors.primaryContainer
                        : colors.onPrimary,
                    minimumSize: const Size.square(44),
                  ),
                  onPressed: _toggle,
                  icon: Icon(
                    playing ? Icons.pause_rounded : Icons.play_arrow_rounded,
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      VoiceBars(
                        bars: _levels == null
                            ? null
                            : voiceBars(_levels!.levels, 42),
                        progress: playback.progress(meta),
                        color: accent,
                        label: strings.voice,
                        onSeek: current
                            ? (share) => playback.seek(meta, share)
                            : null,
                      ),
                      const SizedBox(height: 2),
                      Row(
                        children: [
                          Text(
                            shown == null ? '–:––' : clockText(shown),
                            style: theme.textTheme.labelSmall?.copyWith(
                              color: accent,
                              fontFeatures: const [
                                FontFeature.tabularFigures(),
                              ],
                            ),
                          ),
                          const Spacer(),
                          if (current)
                            InkWell(
                              borderRadius: BorderRadius.circular(8),
                              onTap: playback.nextSpeed,
                              child: Semantics(
                                button: true,
                                label: strings.mediaSpeed,
                                child: Padding(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 8,
                                    vertical: 2,
                                  ),
                                  child: Text(
                                    speedText(playback.speed),
                                    style: theme.textTheme.labelMedium
                                        ?.copyWith(
                                          color: accent,
                                          fontWeight: FontWeight.w700,
                                        ),
                                  ),
                                ),
                              ),
                            ),
                        ],
                      ),
                    ],
                  ),
                ),
                if (transcript != null)
                  GestureDetector(
                    onSecondaryTap: _chooseLanguage,
                    child: IconButton(
                      key: const ValueKey('voice-transcribe'),
                      tooltip: transcript.problem != null
                          ? _problemText(strings, transcript.problem!)
                          : transcript.expanded
                          ? strings.voiceCollapse
                          : strings.voiceTranscribe,
                      style: IconButton.styleFrom(
                        foregroundColor: accent,
                        backgroundColor: accent.withValues(alpha: .10),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(13),
                        ),
                      ),
                      onLongPress: _chooseLanguage,
                      onPressed: _toggleTranscript,
                      icon: transcript.working && !transcript.expanded
                          ? const SizedBox.square(
                              dimension: 18,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : transcript.problem != null
                          ? const Icon(Icons.refresh_rounded)
                          : transcript.expanded
                          ? const Icon(Icons.keyboard_arrow_up_rounded)
                          : const Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(Icons.arrow_forward_rounded, size: 17),
                                Text(
                                  'A',
                                  style: TextStyle(
                                    fontWeight: FontWeight.w700,
                                    fontSize: 16,
                                  ),
                                ),
                              ],
                            ),
                    ),
                  ),
              ],
            ),
            if (transcript != null && transcript.expanded)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Semantics(
                  liveRegion: true,
                  child: _transcriptView(transcript, theme, accent),
                ),
              ),
          ],
        ),
      );
    },
  );
}

String speedText(double speed) =>
    '${speed == speed.roundToDouble() ? speed.toInt() : speed}×';

/// The loudness of a recording as bars; null while it is not known.
class VoiceBars extends StatelessWidget {
  const VoiceBars({
    super.key,
    required this.bars,
    required this.progress,
    required this.color,
    required this.label,
    this.onSeek,
    this.height = 30,
  });

  final List<double>? bars;
  final double progress;
  final Color color;
  final String label;
  final void Function(double share)? onSeek;
  final double height;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      void seek(Offset at) =>
          onSeek?.call((at.dx / box.maxWidth).clamp(0.0, 1.0));
      return Semantics(
        slider: onSeek != null,
        label: label,
        value: '${(progress * 100).round()}%',
        increasedValue: '${((progress + .1).clamp(0, 1) * 100).round()}%',
        decreasedValue: '${((progress - .1).clamp(0, 1) * 100).round()}%',
        onIncrease: onSeek == null
            ? null
            : () => onSeek!((progress + .1).clamp(0, 1)),
        onDecrease: onSeek == null
            ? null
            : () => onSeek!((progress - .1).clamp(0, 1)),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTapDown: onSeek == null ? null : (d) => seek(d.localPosition),
          onHorizontalDragUpdate: onSeek == null
              ? null
              : (d) => seek(d.localPosition),
          child: CustomPaint(
            size: Size(box.maxWidth, height),
            painter: _BarsPainter(bars, progress, color),
          ),
        ),
      );
    },
  );
}

class _BarsPainter extends CustomPainter {
  const _BarsPainter(this.bars, this.progress, this.color);

  final List<double>? bars;
  final double progress;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final values = bars ?? List.filled(42, .12);
    final step = size.width / values.length;
    final width = math.max(2.0, step * .6);
    final heard = Paint()..color = color;
    final rest = Paint()..color = color.withValues(alpha: .35);
    for (final (i, value) in values.indexed) {
      final height = math.max(width, value * size.height);
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(
            i * step + (step - width) / 2,
            (size.height - height) / 2,
            width,
            height,
          ),
          Radius.circular(width / 2),
        ),
        (i + .5) / values.length <= progress ? heard : rest,
      );
    }
  }

  @override
  bool shouldRepaint(_BarsPainter old) =>
      old.progress != progress || old.bars != bars || old.color != color;
}
