import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';

import '../l10n/app_localizations.dart';
import 'cutout.dart';

/// Draws the finished sticker with a longer side of at most the given number
/// of pixels.
typedef CutoutResult = Future<Uint8List> Function(int side);

/// Removes the background of [image]; null if cancelled. Disposes of [image].
Future<CutoutResult?> cutOut(BuildContext context, ui.Image image) async {
  final cutout = await Cutout.of(image);
  image.dispose();
  if (!context.mounted) return null;
  return Navigator.push<CutoutResult>(
    context,
    MaterialPageRoute(
      fullscreenDialog: true,
      builder: (_) => CutoutPage(cutout: cutout),
    ),
  );
}

enum _Tool { wand, eraser, restore, lasso }

class CutoutPage extends StatefulWidget {
  const CutoutPage({super.key, required this.cutout});

  final Cutout cutout;

  @override
  State<CutoutPage> createState() => _CutoutPageState();
}

class _CutoutPageState extends State<CutoutPage> {
  Cutout get _cutout => widget.cutout;

  _Tool _tool = _Tool.wand;
  bool _outline = false;
  double _tolerance = 28;
  double _radius = 26;
  ui.Image? _shown;
  bool _decoding = false;
  bool _stale = false;
  List<Offset>? _lasso; // in pixels of the picture

  @override
  void initState() {
    super.initState();
    unawaited(_refresh());
  }

  @override
  void dispose() {
    _shown?.dispose();
    super.dispose();
  }

  /// Shows the pixels as they are now; a change meanwhile shows them again.
  Future<void> _refresh() async {
    if (_decoding) {
      _stale = true;
      return;
    }
    _decoding = true;
    do {
      _stale = false;
      final image = await _cutout.image();
      if (!mounted) {
        image.dispose();
        return;
      }
      final old = _shown;
      setState(() => _shown = image);
      // The old one may still be in the frame being drawn.
      WidgetsBinding.instance.addPostFrameCallback((_) => old?.dispose());
    } while (_stale);
    _decoding = false;
  }

  void _change(void Function() change) {
    setState(() {
      _cutout.checkpoint();
      change();
    });
    unawaited(_refresh());
  }

  Rect _fit(Size box) {
    final size = applyBoxFit(
      BoxFit.contain,
      Size(_cutout.width.toDouble(), _cutout.height.toDouble()),
      box,
    ).destination;
    return Alignment.center.inscribe(size, Offset.zero & box);
  }

  Offset _pixel(Offset point, Rect shown) => Offset(
    (point.dx - shown.left) / shown.width * _cutout.width,
    (point.dy - shown.top) / shown.height * _cutout.height,
  );

  void _tap(Offset point, Rect shown) {
    final at = _pixel(point, shown);
    switch (_tool) {
      case _Tool.wand:
        _change(
          () => _cutout.eraseAt(at.dx.floor(), at.dy.floor(), _tolerance),
        );
      case _Tool.eraser || _Tool.restore:
        setState(_cutout.checkpoint);
        _brush(point, shown);
      case _Tool.lasso:
        break;
    }
  }

  void _start(Offset point, Rect shown) {
    switch (_tool) {
      case _Tool.wand:
        break;
      case _Tool.eraser || _Tool.restore:
        setState(_cutout.checkpoint);
        _brush(point, shown);
      case _Tool.lasso:
        setState(() => _lasso = [_pixel(point, shown)]);
    }
  }

  void _move(Offset point, Rect shown) {
    switch (_tool) {
      case _Tool.wand:
        break;
      case _Tool.eraser || _Tool.restore:
        _brush(point, shown);
      case _Tool.lasso:
        if (_lasso case final lasso?) {
          setState(() => lasso.add(_pixel(point, shown)));
        }
    }
  }

  void _brush(Offset point, Rect shown) {
    final at = _pixel(point, shown);
    _cutout.brush(
      at.dx,
      at.dy,
      _radius * _cutout.width / shown.width,
      restore: _tool == _Tool.restore,
    );
    unawaited(_refresh());
  }

  void _end() {
    final lasso = _lasso;
    if (lasso == null) return;
    setState(() => _lasso = null);
    if (lasso.length > 2) _change(() => _cutout.keepInside(lasso));
  }

  @override
  Widget build(BuildContext context) {
    final strings = AppLocalizations.of(context);
    final colors = Theme.of(context).colorScheme;
    final tools = {
      _Tool.wand: (Icons.auto_fix_high_rounded, strings.cutoutWand),
      _Tool.eraser: (Icons.cleaning_services_outlined, strings.cutoutErase),
      _Tool.restore: (Icons.healing_outlined, strings.cutoutRestore),
      _Tool.lasso: (Icons.gesture_rounded, strings.cutoutLasso),
    };
    return Scaffold(
      appBar: AppBar(
        title: Text(strings.cutout),
        actions: [
          IconButton(
            key: const ValueKey('cutout-undo'),
            tooltip: strings.cutoutUndo,
            onPressed: _cutout.canUndo
                ? () {
                    setState(_cutout.undo);
                    unawaited(_refresh());
                  }
                : null,
            icon: const Icon(Icons.undo_rounded),
          ),
          IconButton(
            tooltip: strings.cutoutReset,
            onPressed: () => _change(() => _cutout.reset()),
            icon: const Icon(Icons.restart_alt_rounded),
          ),
        ],
      ),
      body: SafeArea(
        child: Column(
          children: [
            Expanded(
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: LayoutBuilder(
                  builder: (context, box) {
                    final shown = _fit(box.biggest);
                    return GestureDetector(
                      key: const ValueKey('cutout-picture'),
                      onTapUp: (d) => _tap(d.localPosition, shown),
                      onPanStart: (d) => _start(d.localPosition, shown),
                      onPanUpdate: (d) => _move(d.localPosition, shown),
                      onPanEnd: (_) => _end(),
                      onPanCancel: _end,
                      child: CustomPaint(
                        size: Size.infinite,
                        painter: _CutoutPainter(
                          _shown,
                          shown,
                          outline: _outline,
                          lasso: _lasso == null
                              ? const []
                              : [
                                  for (final p in _lasso!)
                                    Offset(
                                      shown.left +
                                          p.dx / _cutout.width * shown.width,
                                      shown.top +
                                          p.dy / _cutout.height * shown.height,
                                    ),
                                ],
                          color: colors.primary,
                        ),
                      ),
                    );
                  },
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              child: Wrap(
                spacing: 8,
                runSpacing: 4,
                alignment: WrapAlignment.center,
                children: [
                  for (final MapEntry(key: tool, value: (icon, label))
                      in tools.entries)
                    ChoiceChip(
                      key: ValueKey('cutout-${tool.name}'),
                      avatar: Icon(icon),
                      label: Text(label),
                      showCheckmark: false,
                      selected: _tool == tool,
                      onSelected: (_) => setState(() => _tool = tool),
                    ),
                  ActionChip(
                    key: const ValueKey('cutout-auto'),
                    avatar: const Icon(Icons.wallpaper_rounded),
                    label: Text(strings.cutoutAuto),
                    onPressed: () =>
                        _change(() => _cutout.eraseBackground(_tolerance)),
                  ),
                ],
              ),
            ),
            SizedBox(
              height: 48,
              child: switch (_tool) {
                _Tool.wand => _slider(
                  strings.cutoutTolerance,
                  _tolerance,
                  5,
                  80,
                  (value) => _tolerance = value,
                ),
                _Tool.eraser || _Tool.restore => _slider(
                  strings.cutoutSize,
                  _radius,
                  6,
                  70,
                  (value) => _radius = value,
                ),
                _Tool.lasso => Center(child: Text(strings.cutoutLassoHint)),
              },
            ),
            Padding(
              padding: const EdgeInsets.all(12),
              child: Row(
                children: [
                  Expanded(
                    child: SwitchListTile(
                      key: const ValueKey('cutout-outline'),
                      contentPadding: EdgeInsets.zero,
                      value: _outline,
                      title: Text(strings.cutoutOutline),
                      onChanged: (value) => setState(() => _outline = value),
                    ),
                  ),
                  const SizedBox(width: 12),
                  FilledButton(
                    key: const ValueKey('cutout-done'),
                    onPressed: () {
                      final outline = _outline;
                      Navigator.pop<CutoutResult>(
                        context,
                        (side) => _cutout.render(side, outline: outline),
                      );
                    },
                    child: Text(strings.editorDone),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _slider(
    String label,
    double value,
    double min,
    double max,
    void Function(double value) set,
  ) => Row(
    children: [
      const SizedBox(width: 16),
      Text(label),
      Expanded(
        child: Slider(
          value: value,
          min: min,
          max: max,
          onChanged: (value) => setState(() => set(value)),
        ),
      ),
    ],
  );
}

class _CutoutPainter extends CustomPainter {
  const _CutoutPainter(
    this.image,
    this.shown, {
    required this.outline,
    required this.lasso,
    required this.color,
  });

  final ui.Image? image;
  final Rect shown;
  final bool outline;
  final List<Offset> lasso;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    // A checkerboard shows what is transparent.
    const square = 12.0;
    canvas.save();
    canvas.clipRect(shown);
    canvas.drawRect(shown, Paint()..color = const Color(0xFF6E6E6E));
    final light = Paint()..color = const Color(0xFF8E8E8E);
    for (var row = 0; row * square < shown.height; row++) {
      for (var column = row.isEven ? 0 : 1; column * square < shown.width; column += 2) {
        canvas.drawRect(
          Rect.fromLTWH(
            shown.left + column * square,
            shown.top + row * square,
            square,
            square,
          ),
          light,
        );
      }
    }
    if (image case final image?) {
      paintCutout(canvas, image, shown, outline: outline);
    }
    canvas.restore();
    if (lasso.length > 1) {
      canvas.drawPath(
        Path()..addPolygon(lasso, false),
        Paint()
          ..color = color
          ..style = PaintingStyle.stroke
          ..strokeWidth = 3,
      );
    }
  }

  @override
  bool shouldRepaint(_CutoutPainter old) => true;
}
