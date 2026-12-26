import 'package:material_ui/material_ui.dart';

class StickerEntranceTracker {
  final _pending = <String>{};
  final _played = <String>{};

  void queue(String messageId) {
    if (_played.contains(messageId)) return;
    _pending.add(messageId);
    _trim(_pending);
  }

  bool shouldPlay(String messageId) => _pending.contains(messageId);

  void markPlayed(String messageId) {
    _pending.remove(messageId);
    _played.add(messageId);
    _trim(_played);
  }

  void cancel(String messageId) => _pending.remove(messageId);

  void _trim(Set<String> ids) {
    if (ids.length > 100) ids.remove(ids.first);
  }
}

/// A short, one-shot scale-and-tilt entrance for a newly shown sticker.
class StickerMotion extends StatefulWidget {
  const StickerMotion({
    super.key,
    required this.playOnce,
    this.ready = true,
    required this.child,
    this.onPlayed,
  });

  final bool playOnce;
  final bool ready;
  final Widget child;
  final VoidCallback? onPlayed;

  @override
  State<StickerMotion> createState() => _StickerMotionState();
}

class _StickerMotionState extends State<StickerMotion>
    with SingleTickerProviderStateMixin {
  late final _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 520),
    value: widget.playOnce ? 0 : 1,
  );
  late final _pop = CurvedAnimation(
    parent: _controller,
    curve: Curves.easeOutBack,
  );
  var _scheduled = false;
  var _completionReported = false;
  var _generation = 0;

  @override
  void initState() {
    super.initState();
    _controller.addListener(_onValueChanged);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_completionReported) return;
    if (!TickerMode.valuesOf(context).enabled) {
      if (_controller.isAnimating) _controller.stop();
      _generation++;
      _scheduled = false;
      return;
    }
    _startWhenReady();
  }

  @override
  void didUpdateWidget(covariant StickerMotion oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!oldWidget.playOnce && widget.playOnce) {
      _generation++;
      _completionReported = false;
      _controller.value = 0;
      _scheduled = false;
    } else if (oldWidget.playOnce && !widget.playOnce) {
      _generation++;
      _controller.value = 1;
      _scheduled = false;
    }
    if ((!oldWidget.ready && widget.ready) ||
        (!oldWidget.playOnce && widget.playOnce)) {
      _startWhenReady();
    }
  }

  void _startWhenReady() {
    if (_scheduled ||
        _completionReported ||
        !widget.playOnce ||
        !widget.ready ||
        !TickerMode.valuesOf(context).enabled) {
      return;
    }
    if (_animationsDisabled(context)) {
      _scheduled = true;
      _controller.value = 1;
      _reportPlayed();
      return;
    }
    _scheduled = true;
    final generation = _generation;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || generation != _generation) return;
      if (!widget.playOnce || !widget.ready) {
        _scheduled = false;
        return;
      }
      if (_animationsDisabled(context)) {
        _controller.value = 1;
        _reportPlayed();
        return;
      }
      _controller.forward();
    });
  }

  void _onValueChanged() {
    if (_controller.value >= 1 && widget.playOnce) _reportPlayed();
  }

  void _reportPlayed() {
    if (_completionReported) return;
    _completionReported = true;
    final generation = _generation;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && widget.playOnce && generation == _generation) {
        widget.onPlayed?.call();
      }
    });
  }

  @override
  void dispose() {
    _pop.dispose();
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: _pop,
    child: widget.child,
    builder: (context, child) {
      final progress = _animationsDisabled(context) ? 1.0 : _pop.value;
      return Transform.rotate(
        angle: -.24 * (1 - progress),
        child: Transform.scale(
          key: const ValueKey('sticker-motion-scale'),
          scale: .25 + .75 * progress,
          child: child,
        ),
      );
    },
  );

  bool _animationsDisabled(BuildContext context) =>
      MediaQuery.disableAnimationsOf(context) ||
      MediaQuery.of(context).reduceMotion;
}
