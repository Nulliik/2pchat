import 'dart:async';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';

import '../chat/caption_helper.dart';
import '../chat/view_once_button.dart';
import '../engine/engine_service.dart';
import '../l10n/app_localizations.dart';
import '../keyboard_privacy.dart';
import '../messenger/file_message.dart';
import 'media_controller.dart';
import 'media_files.dart';
import 'video_page.dart';
import 'video_transcoder.dart';

/// A video that is ready to be sent: the chosen file, or [draft] of it.
typedef VideoChoice = ({String caption, int? draft, bool oneTime});

/// Cuts, compresses and captions a video before it is sent; null if cancelled.
Future<VideoChoice?> editVideo(
  BuildContext context, {
  required EngineService engine,
  required String path,
  required String name,
  required int size,
  CaptionHelper? captionHelper,

  /// Shows the view-once switch in the caption, starting at this value.
  bool? oneTime,
}) => Navigator.push<VideoChoice>(
  context,
  MaterialPageRoute(
    fullscreenDialog: true,
    builder: (_) => VideoEditor(
      path: path,
      name: name,
      size: size,
      transcoder: VideoTranscoder(discard: engine.closeMedia),
      captionHelper: captionHelper,
      oneTime: oneTime,
    ),
  ),
);

class VideoEditor extends StatefulWidget {
  const VideoEditor({
    super.key,
    required this.path,
    required this.name,
    required this.size,
    required this.transcoder,
    this.captionHelper,
    this.oneTime,
  });

  final String path;
  final String name;
  final int size;
  final VideoTranscoder transcoder;
  final CaptionHelper? captionHelper;

  /// Null hides the view-once switch.
  final bool? oneTime;

  @override
  State<VideoEditor> createState() => _VideoEditorState();
}

class _VideoEditorState extends State<VideoEditor> {
  static const _frames = 10;
  static const _shortest = Duration(seconds: 1);

  final _caption = TextEditingController();
  final _captionFocus = FocusNode();
  late bool _oneTime = widget.oneTime ?? false;
  final _strip = <ui.Image>[];
  MediaController? _player;
  VideoSource? _source;
  Duration _from = Duration.zero;
  Duration _to = Duration.zero;
  VideoQuality _quality = VideoQuality.original;
  bool _failed = false;

  Duration get _range => _to - _from;

  void _playerChanged(MediaController? player) {
    _player?.removeListener(_onPlayer);
    _player = player;
    if (player == null) return;
    player.addListener(_onPlayer);
    if (player.texture != null && _strip.length < _frames) {
      unawaited(_loadStrip(player));
    }
    if (_source != null) return;
    _source = VideoSource(
      width: player.width,
      height: player.height,
      length: player.duration,
      size: widget.size,
    );
    _to = player.duration;
    final choices = _source!.choices(_range);
    _quality = choices.contains(VideoQuality.medium)
        ? VideoQuality.medium
        : choices.lastOrNull ?? VideoQuality.original;
  }

  Future<void> _loadStrip(MediaController player) async {
    final length = player.duration;
    try {
      await VideoFrames.open(
        file: widget.path,
        side: 128,
        use: (_, next) async {
          for (
            var i = _strip.length;
            i < _frames && mounted && player == _player;
            i++
          ) {
            final at = length.inMilliseconds * i ~/ _frames;
            final frame = await next(at, seek: true);
            if (!mounted || player != _player || frame == null) return;
            final done = Completer<ui.Image>();
            ui.decodeImageFromPixels(
              frame.pixels,
              frame.width,
              frame.height,
              ui.PixelFormat.rgba8888,
              done.complete,
            );
            final image = await done.future;
            if (!mounted || player != _player) return image.dispose();
            setState(() => _strip.add(image));
          }
        },
      );
    } on EngineFailure {
      // The strip stays empty.
    }
  }

  /// Plays only what will be sent.
  void _onPlayer() {
    final player = _player;
    if (player == null || !player.playing) return;
    if (player.position >= _to && _to < player.duration) {
      Timer.run(() async {
        if (!mounted || _player != player) return;
        await player.pause();
        await player.seek(_from);
      });
    } else if (player.position < _from) {
      Timer.run(() {
        if (mounted) unawaited(player.seek(_from));
      });
    }
  }

  @override
  void dispose() {
    unawaited(widget.transcoder.cancel().catchError((Object _) {}));
    _player?.removeListener(_onPlayer);
    _caption.dispose();
    _captionFocus.dispose();
    for (final image in _strip) {
      image.dispose();
    }
    super.dispose();
  }

  void _trim(RangeValues values) {
    final player = _player!;
    final length = player.duration;
    var from = length * values.start;
    var to = length * values.end;
    final moved = from != _from;
    if (to - from < _shortest) {
      if (moved) {
        from = to - _shortest;
        if (from < Duration.zero) from = Duration.zero;
      } else {
        to = from + _shortest;
        if (to > length) to = length;
      }
    }
    if (from == _from && to == _to) return;
    setState(() {
      _from = from;
      _to = to;
      if (_source!.plan(_quality, _range) == null) {
        _quality = _source!.choices(_range).lastOrNull ?? VideoQuality.original;
      }
    });
    if (player.playing) unawaited(player.pause());
    unawaited(player.seek(moved ? from : to));
  }

  Future<void> _send() async {
    final plan = _source?.plan(_quality, _range);
    // A file that cannot be played may still be sent as it is.
    if (plan == null || !plan.encode) {
      Navigator.pop(context, (
        caption: _caption.text.trim(),
        draft: null,
        oneTime: _oneTime,
      ));
      return;
    }
    setState(() => _failed = false);
    unawaited(_player?.pause());
    try {
      final draft = await widget.transcoder.run(
        path: widget.path,
        from: _from,
        to: _to,
        plan: plan,
      );
      if (draft == null) return;
      if (!mounted) return await widget.transcoder.discard(draft);
      Navigator.pop(context, (
        caption: _caption.text.trim(),
        draft: draft,
        oneTime: _oneTime,
      ));
    } on MediaFailure {
      if (mounted) setState(() => _failed = true);
    }
  }

  @override
  Widget build(BuildContext context) => ValueListenableBuilder(
    valueListenable: widget.transcoder.progress,
    builder: (context, progress, _) => PopScope(
      // Going back first stops the work.
      canPop: progress == null,
      onPopInvokedWithResult: (popped, _) {
        if (!popped) unawaited(widget.transcoder.cancel());
      },
      child: VideoPage(
        title: widget.name,
        open: () => MediaController.open(path: widget.path, video: true),
        onPlayerChanged: _playerChanged,
        bottom: (context, player) => ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.sizeOf(context).height / 2,
          ),
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(12),
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 720),
                child: progress == null
                    ? _controls(context, player)
                    : _working(context, progress),
              ),
            ),
          ),
        ),
      ),
    ),
  );

  Widget _working(BuildContext context, double progress) {
    final strings = AppLocalizations.of(context);
    return Row(
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: 8,
            children: [
              Text(strings.videoConverting((progress * 100).round())),
              LinearProgressIndicator(value: progress),
            ],
          ),
        ),
        const SizedBox(width: 12),
        TextButton(
          key: const ValueKey('video-cancel'),
          onPressed: () => unawaited(widget.transcoder.cancel()),
          child: Text(MaterialLocalizations.of(context).cancelButtonLabel),
        ),
      ],
    );
  }

  Widget _controls(BuildContext context, MediaController? player) {
    final strings = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final source = _source;
    final plan = source?.plan(_quality, _range);
    final tooLarge = plan == null && widget.size > maxSentFile;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (player != null && player.duration > _shortest * 1.5) ...[
          TrimBar(
            strip: _strip,
            count: _frames,
            length: player.duration,
            from: _from,
            to: _to,
            position: player.position,
            onChanged: _trim,
          ),
          const SizedBox(height: 4),
          Text(
            _range < player.duration
                ? strings.videoPart(
                    clockText(_from),
                    clockText(_to),
                    clockText(_range),
                  )
                : strings.videoWhole(clockText(player.duration)),
            style: theme.textTheme.bodySmall,
          ),
        ],
        if (source != null) ...[
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 4,
            children: [
              for (final quality in source.choices(_range))
                ChoiceChip(
                  key: ValueKey('video-${quality.name}'),
                  selected: quality == _quality,
                  onSelected: (_) => setState(() => _quality = quality),
                  label: Text(
                    '${quality == VideoQuality.original ? strings.videoOriginal : '${quality.side}p'}'
                    ' · ${source.plan(quality, _range)!.encode ? '≈ ' : ''}'
                    '${fileSizeText(source.plan(quality, _range)!.size)}',
                  ),
                ),
            ],
          ),
        ],
        if (_failed || tooLarge)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(
              tooLarge
                  ? strings.attachmentSizeError
                  : strings.videoConvertError,
              style: TextStyle(color: theme.colorScheme.error),
            ),
          ),
        const SizedBox(height: 8),
        ?widget.captionHelper?.call(_caption, _captionFocus),
        Row(
          children: [
            Expanded(
              child: TextField(
                enableIMEPersonalizedLearning: !KeyboardPrivacyScope.of(context)
                    .enabled,
                key: const ValueKey('video-caption'),
                controller: _caption,
                focusNode: _captionFocus,
                maxLength: 1000,
                minLines: 1,
                maxLines: 3,
                decoration: InputDecoration(
                  hintText: strings.editorCaption,
                  counterText: '',
                  suffixIcon: widget.oneTime == null
                      ? null
                      : ViewOnceButton(
                          key: const ValueKey('video-one-time'),
                          value: _oneTime,
                          onChanged: (value) =>
                              setState(() => _oneTime = value),
                        ),
                ),
              ),
            ),
            const SizedBox(width: 8),
            IconButton.filled(
              key: const ValueKey('video-send'),
              tooltip: strings.peerSend,
              onPressed: tooLarge ? null : _send,
              icon: const Icon(Icons.arrow_upward_rounded),
            ),
          ],
        ),
      ],
    );
  }
}

/// Pictures of a video with two handles around the part that is sent.
class TrimBar extends StatelessWidget {
  const TrimBar({
    super.key,
    required this.strip,
    required this.count,
    required this.length,
    required this.from,
    required this.to,
    required this.position,
    required this.onChanged,
  });

  final List<ui.Image> strip;
  final int count;
  final Duration length;
  final Duration from;
  final Duration to;
  final Duration position;
  final ValueChanged<RangeValues> onChanged;

  static const _height = 56.0;
  static const _handle = 14.0;

  double _share(Duration at) => length == Duration.zero
      ? 0
      : (at.inMilliseconds / length.inMilliseconds).clamp(0.0, 1.0);

  @override
  Widget build(BuildContext context) {
    final strings = AppLocalizations.of(context);
    final colors = Theme.of(context).colorScheme;
    return SizedBox(
      height: _height,
      child: Stack(
        fit: StackFit.expand,
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: _handle),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(8),
              child: Row(
                children: [
                  for (var i = 0; i < count; i++)
                    Expanded(
                      child: SizedBox(
                        height: _height,
                        child: i < strip.length
                            ? RawImage(image: strip[i], fit: BoxFit.cover)
                            : ColoredBox(color: colors.surfaceContainerHigh),
                      ),
                    ),
                ],
              ),
            ),
          ),
          IgnorePointer(
            child: CustomPaint(
              painter: _TrimPainter(
                from: _share(from),
                to: _share(to),
                position: _share(position),
                color: colors.primary,
              ),
            ),
          ),
          SliderTheme(
            data: SliderThemeData(
              trackHeight: _height,
              rangeTrackShape: const _NoTrack(),
              rangeThumbShape: _HandleShape(colors.primary, colors.onPrimary),
              overlayShape: SliderComponentShape.noOverlay,
            ),
            child: RangeSlider(
              key: const ValueKey('video-trim'),
              values: RangeValues(_share(from), _share(to)),
              labels: RangeLabels(clockText(from), clockText(to)),
              semanticFormatterCallback: (value) =>
                  '${strings.videoTrim} ${clockText(length * value)}',
              onChanged: onChanged,
            ),
          ),
        ],
      ),
    );
  }
}

class _TrimPainter extends CustomPainter {
  const _TrimPainter({
    required this.from,
    required this.to,
    required this.position,
    required this.color,
  });

  final double from;
  final double to;
  final double position;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    const inset = TrimBar._handle;
    final width = size.width - 2 * inset;
    final left = inset + width * from;
    final right = inset + width * to;
    final shade = Paint()..color = Colors.black.withValues(alpha: .65);
    canvas
      ..drawRect(Rect.fromLTRB(inset, 0, left, size.height), shade)
      ..drawRect(
        Rect.fromLTRB(right, 0, size.width - inset, size.height),
        shade,
      );
    final edge = Paint()
      ..color = color
      ..strokeWidth = 3;
    canvas
      ..drawLine(Offset(left, 1.5), Offset(right, 1.5), edge)
      ..drawLine(
        Offset(left, size.height - 1.5),
        Offset(right, size.height - 1.5),
        edge,
      );
    final at = inset + width * position;
    canvas.drawLine(
      Offset(at, 3),
      Offset(at, size.height - 3),
      Paint()
        ..color = Colors.white
        ..strokeWidth = 2,
    );
  }

  @override
  bool shouldRepaint(_TrimPainter old) =>
      old.from != from ||
      old.to != to ||
      old.position != position ||
      old.color != color;
}

class _NoTrack extends RoundedRectRangeSliderTrackShape {
  const _NoTrack();

  @override
  bool get isRounded => false;

  @override
  Rect getPreferredRect({
    required RenderBox parentBox,
    Offset offset = Offset.zero,
    required SliderThemeData sliderTheme,
    bool isEnabled = false,
    bool isDiscrete = false,
  }) => Rect.fromLTRB(
    offset.dx + TrimBar._handle,
    offset.dy,
    offset.dx + parentBox.size.width - TrimBar._handle,
    offset.dy + parentBox.size.height,
  );

  @override
  void paint(
    PaintingContext context,
    Offset offset, {
    required RenderBox parentBox,
    required SliderThemeData sliderTheme,
    required Animation<double> enableAnimation,
    required Offset startThumbCenter,
    required Offset endThumbCenter,
    bool isEnabled = false,
    bool isDiscrete = false,
    required TextDirection textDirection,
    double additionalActiveTrackHeight = 2,
  }) {}
}

class _HandleShape extends RangeSliderThumbShape {
  const _HandleShape(this.color, this.mark);

  final Color color;
  final Color mark;

  @override
  Size getPreferredSize(bool isEnabled, bool isDiscrete) =>
      const Size(TrimBar._handle * 2, TrimBar._height);

  @override
  void paint(
    PaintingContext context,
    Offset center, {
    required Animation<double> activationAnimation,
    required Animation<double> enableAnimation,
    bool isDiscrete = false,
    bool isEnabled = false,
    bool? isOnTop,
    required SliderThemeData sliderTheme,
    TextDirection? textDirection,
    Thumb? thumb,
    bool? isPressed,
  }) {
    final outer = thumb == Thumb.start
        ? -TrimBar._handle / 2
        : TrimBar._handle / 2;
    final middle = center.translate(outer, 0);
    context.canvas
      ..drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromCenter(
            center: middle,
            width: TrimBar._handle,
            height: TrimBar._height,
          ),
          const Radius.circular(6),
        ),
        Paint()..color = color,
      )
      ..drawLine(
        middle.translate(0, -8),
        middle.translate(0, 8),
        Paint()
          ..color = mark
          ..strokeWidth = 2
          ..strokeCap = StrokeCap.round,
      );
  }
}
