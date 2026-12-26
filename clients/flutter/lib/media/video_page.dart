import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../l10n/app_localizations.dart';
import 'media_controller.dart';
import 'media_files.dart';
import 'voice_message.dart';

/// The first picture of a video in a conversation.
class VideoTile extends StatefulWidget {
  const VideoTile({
    super.key,
    required this.poster,
    required this.unasked,
    required this.onOpen,
    this.size = const Size(260, 180),
  });

  final Future<VideoPoster?> Function() poster;

  /// Whether the picture may be decoded before the user plays the video.
  final bool unasked;
  final VoidCallback onOpen;
  final Size size;

  @override
  State<VideoTile> createState() => _VideoTileState();
}

class _VideoTileState extends State<VideoTile> {
  late final Future<VideoPoster?> _poster = widget.unasked
      ? widget.poster()
      : Future.value();

  @override
  Widget build(BuildContext context) {
    final strings = AppLocalizations.of(context);
    return Semantics(
      button: true,
      label: strings.video,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(12),
        child: SizedBox.fromSize(
          size: widget.size,
          child: Material(
            color: Colors.black87,
            child: InkWell(
              key: const ValueKey('video-open'),
              onTap: widget.onOpen,
              child: FutureBuilder(
                future: _poster,
                builder: (context, snapshot) {
                  final poster = snapshot.data;
                  return Stack(
                    fit: StackFit.expand,
                    children: [
                      if (poster != null)
                        RawImage(image: poster.image, fit: BoxFit.cover),
                      const Center(
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            color: Colors.black54,
                            shape: BoxShape.circle,
                          ),
                          child: Padding(
                            padding: EdgeInsets.all(10),
                            child: Icon(
                              Icons.play_arrow_rounded,
                              color: Colors.white,
                              size: 32,
                            ),
                          ),
                        ),
                      ),
                      if (poster != null && poster.length > Duration.zero)
                        PositionedDirectional(
                          end: 8,
                          bottom: 8,
                          child: DecoratedBox(
                            decoration: BoxDecoration(
                              color: Colors.black54,
                              borderRadius: BorderRadius.circular(8),
                            ),
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 6,
                                vertical: 2,
                              ),
                              child: Text(
                                clockText(poster.length),
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontSize: 12,
                                ),
                              ),
                            ),
                          ),
                        ),
                    ],
                  );
                },
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Plays a video over the whole window.
class VideoPage extends StatefulWidget {
  const VideoPage({
    super.key,
    required this.title,
    required this.open,
    this.onSave,
    this.bottom,
    this.autoplay = true,
    this.onPlayerChanged,
  });

  final String title;
  final Future<MediaController> Function() open;
  final VoidCallback? onSave;

  /// Shown below the controls, for example to send the video.
  final Widget Function(BuildContext context, MediaController? player)? bottom;
  final bool autoplay;
  final ValueChanged<MediaController?>? onPlayerChanged;

  @override
  State<VideoPage> createState() => _VideoPageState();
}

class _VideoPageState extends State<VideoPage> {
  MediaController? _player;
  MediaController? _restoring;
  late final AppLifecycleListener _lifecycle;
  Timer? _hide;
  bool _controls = true;
  bool _failed = false;
  bool _muted = false;
  bool _seeking = false;

  int _generation = 0;
  bool _active = false;
  bool _visible = true;
  bool _initial = true;
  Duration _position = Duration.zero;
  double _speed = 1;
  bool _ended = false;

  @override
  void initState() {
    super.initState();
    final state = WidgetsBinding.instance.lifecycleState;
    _visible =
        state != AppLifecycleState.hidden && state != AppLifecycleState.paused;
    _lifecycle = AppLifecycleListener(
      onHide: () => _visibility(false),
      onShow: () => _visibility(true),
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _activate(_visible && TickerMode.valuesOf(context).enabled);
  }

  void _visibility(bool visible) {
    _visible = visible;
    setState(() => _activate(visible && TickerMode.valuesOf(context).enabled));
  }

  void _activate(bool active) {
    if (_active == active) return;
    _active = active;
    if (active && !_failed) {
      unawaited(_open(++_generation));
    } else {
      _initial = false;
      _release();
    }
  }

  void _release() {
    _generation++;
    _hide?.cancel();
    _controls = true;
    _seeking = false;
    // An interrupted restore must not replace the saved position with zero.
    _restoring?.dispose();
    _restoring = null;
    final player = _player;
    if (player == null) return;
    _position = player.position;
    _speed = player.speed;
    _ended = player.ended;
    _player = null;
    player.removeListener(_onPlayer);
    widget.onPlayerChanged?.call(null);
    player.dispose();
  }

  Future<void> _open(int generation) async {
    try {
      final player = await widget.open();
      if (!mounted || generation != _generation) {
        player.dispose();
        return;
      }
      if (!_initial) {
        _restoring = player;
        await player.setSpeed(_speed);
        if (_muted) await player.setMuted(true);
        if (_position > Duration.zero) await player.seek(_position);
        if (generation != _generation) return;
        player.ended = _ended;
        _restoring = null;
      }
      _player = player;
      widget.onPlayerChanged?.call(player);
      player.addListener(_onPlayer);
      final autoplay = _initial && widget.autoplay;
      _initial = false;
      _showControls();
      if (autoplay) await player.play();
    } catch (_) {
      if (mounted && generation == _generation) {
        _release();
        setState(() => _failed = true);
      }
    }
  }

  void _onPlayer() {
    if (!mounted) return;
    final player = _player!;
    if (player.failed) {
      // A ChangeNotifier cannot be disposed inside its own notification.
      scheduleMicrotask(() {
        if (mounted && _player == player) {
          _release();
          setState(() => _failed = true);
        }
      });
      return;
    }
    setState(() {
      if (!player.playing) _controls = true;
    });
  }

  void _showControls() {
    _hide?.cancel();
    setState(() => _controls = true);
    _hide = Timer(const Duration(seconds: 3), () {
      if (mounted && !_seeking && (_player?.playing ?? false)) {
        setState(() => _controls = false);
      }
    });
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    _release();
    super.dispose();
  }

  void _skip(int seconds) {
    final player = _player;
    if (player == null) return;
    unawaited(player.seek(player.position + Duration(seconds: seconds)));
    _showControls();
  }

  Future<void> _mute() async {
    setState(() => _muted = !_muted);
    await _player?.setMuted(_muted);
  }

  @override
  Widget build(BuildContext context) {
    final strings = AppLocalizations.of(context);
    final player = _player;
    return Theme(
      data: ThemeData(
        colorScheme: ColorScheme.fromSeed(
          seedColor: Theme.of(context).colorScheme.primary,
          brightness: Brightness.dark,
        ),
      ),
      child: Scaffold(
        backgroundColor: Colors.black,
        body: SafeArea(
          child: Column(
            children: [
              Expanded(
                // Not over the caption, where they are letters.
                child: CallbackShortcuts(
                  bindings: {
                    const SingleActivator(LogicalKeyboardKey.space): () {
                      unawaited(player?.toggle());
                      _showControls();
                    },
                    const SingleActivator(LogicalKeyboardKey.arrowLeft): () =>
                        _skip(-5),
                    const SingleActivator(LogicalKeyboardKey.arrowRight): () =>
                        _skip(5),
                    const SingleActivator(LogicalKeyboardKey.keyM): () =>
                        unawaited(_mute()),
                    const SingleActivator(LogicalKeyboardKey.escape): () =>
                        Navigator.maybePop(context),
                  },
                  child: Focus(
                    autofocus: true,
                    child: MouseRegion(
                      onHover: (_) => _showControls(),
                      child: Stack(
                        fit: StackFit.expand,
                        children: [
                          _picture(strings),
                          _taps(),
                          IgnorePointer(
                            ignoring: !_controls,
                            child: AnimatedOpacity(
                              opacity: _controls ? 1 : 0,
                              duration: const Duration(milliseconds: 200),
                              child: Column(
                                children: [
                                  _top(strings),
                                  const Spacer(),
                                  if (player != null) _bottom(strings, player),
                                ],
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
              if (widget.bottom case final bottom?)
                Builder(builder: (context) => bottom(context, player)),
            ],
          ),
        ),
      ),
    );
  }

  Widget _picture(AppLocalizations strings) {
    final player = _player;
    if (_failed) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Text(strings.mediaError, textAlign: TextAlign.center),
        ),
      );
    }
    if (player == null) {
      return const Center(child: CircularProgressIndicator());
    }
    final texture = player.texture;
    if (texture == null || player.width < 1 || player.height < 1) {
      return const Center(child: Icon(Icons.music_note_rounded, size: 96));
    }
    return Center(
      child: AspectRatio(
        aspectRatio: player.width / player.height,
        child: RotatedBox(
          quarterTurns: player.quarterTurns,
          child: Texture(textureId: texture),
        ),
      ),
    );
  }

  /// A tap shows the controls, two taps on a side skip.
  Widget _taps() => Row(
    children: [
      for (final seconds in const [-10, 10])
        Expanded(
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () {
              if (_controls && (_player?.playing ?? false)) {
                setState(() => _controls = false);
              } else {
                _showControls();
              }
            },
            onDoubleTap: () => _skip(seconds),
          ),
        ),
    ],
  );

  Widget _top(AppLocalizations strings) => DecoratedBox(
    decoration: const BoxDecoration(
      gradient: LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [Colors.black87, Colors.transparent],
      ),
    ),
    child: Row(
      children: [
        IconButton(
          tooltip: MaterialLocalizations.of(context).closeButtonTooltip,
          onPressed: () => Navigator.maybePop(context),
          icon: const Icon(Icons.close_rounded),
        ),
        Expanded(
          child: Text(
            widget.title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ),
        if (widget.onSave case final save?)
          IconButton(
            tooltip: strings.attachmentSave,
            onPressed: save,
            icon: const Icon(Icons.download_rounded),
          ),
      ],
    ),
  );

  Widget _bottom(AppLocalizations strings, MediaController player) =>
      DecoratedBox(
        decoration: const BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.bottomCenter,
            end: Alignment.topCenter,
            colors: [Colors.black87, Colors.transparent],
          ),
        ),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(8, 24, 8, 8),
          child: Row(
            children: [
              IconButton(
                key: const ValueKey('video-play'),
                tooltip: player.playing
                    ? strings.mediaPause
                    : strings.mediaPlay,
                onPressed: () {
                  unawaited(player.toggle());
                  _showControls();
                },
                icon: Icon(
                  player.playing
                      ? Icons.pause_rounded
                      : player.ended
                      ? Icons.replay_rounded
                      : Icons.play_arrow_rounded,
                ),
              ),
              Text(clockText(player.position)),
              Expanded(
                child: Slider(
                  value: player.progress,
                  onChangeStart: (_) => _seeking = true,
                  onChangeEnd: (_) {
                    _seeking = false;
                    _showControls();
                  },
                  onChanged: (share) =>
                      unawaited(player.seek(player.duration * share)),
                ),
              ),
              Text(clockText(player.duration)),
              TextButton(
                onPressed: () {
                  const speeds = [1.0, 1.5, 2.0, .5];
                  unawaited(
                    player.setSpeed(
                      speeds[(speeds.indexOf(player.speed) + 1) %
                          speeds.length],
                    ),
                  );
                  _showControls();
                },
                child: Semantics(
                  label: strings.mediaSpeed,
                  child: Text(speedText(player.speed)),
                ),
              ),
              IconButton(
                isSelected: _muted,
                tooltip: strings.mediaMute,
                onPressed: _mute,
                icon: const Icon(Icons.volume_up_rounded),
                selectedIcon: const Icon(Icons.volume_off_rounded),
              ),
            ],
          ),
        ),
      );
}
