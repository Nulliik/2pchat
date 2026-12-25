import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../l10n/app_localizations.dart';
import 'media_controller.dart';
import 'media_files.dart';
import 'voice.dart';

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
      final accent = widget.outgoing ? colors.onPrimaryContainer : colors.primary;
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
              ],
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
