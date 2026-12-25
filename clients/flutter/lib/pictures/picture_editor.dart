import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';

import '../chat/caption_helper.dart';
import '../chat/view_once_button.dart';
import '../l10n/app_localizations.dart';
import '../keyboard_privacy.dart';
import 'picture_edit.dart';

/// An edited picture. [render] draws it with a longer side of at most the
/// given number of pixels.
typedef EditedPicture = ({
  Future<Uint8List> Function(int side) render,

  /// Nothing was changed and the original was asked for.
  bool original,
  bool high,
  String caption,

  /// The receiver may open it only once.
  bool oneTime,
});

/// Crops, turns and draws on a picture. [use] gets the result.
Future<T?> editPicture<T>(
  BuildContext context,
  Uint8List data, {
  required Future<T> Function(EditedPicture edited) use,
  bool square = false,
  bool mayKeepOriginal = false,
  String? action,
  CaptionHelper? captionHelper,

  /// Shows the view-once switch in the caption, starting at this value.
  bool? oneTime,
}) async {
  final image = await decodePicture(data);
  if (image == null) throw const FormatException('picture');
  try {
    if (!context.mounted) return null;
    final shown = image.clone();
    final result = await Navigator.push<PictureEditorResult>(
      context,
      MaterialPageRoute(
        fullscreenDialog: true,
        builder: (_) => PictureEditor(
          image: shown,
          square: square,
          mayKeepOriginal: mayKeepOriginal,
          action: action,
          captionHelper: captionHelper,
          oneTime: oneTime,
        ),
      ),
    );
    if (result == null) return null;
    return await use((
      render: (side) => result.edit.render(image, side),
      original: result.original,
      high: result.high,
      caption: result.caption,
      oneTime: result.oneTime,
    ));
  } finally {
    image.dispose();
  }
}

typedef PictureEditorResult = ({
  PictureEdit edit,
  bool original,
  bool high,
  String caption,
  bool oneTime,
});

class PictureEditor extends StatefulWidget {
  const PictureEditor({
    super.key,
    required this.image,
    this.square = false,
    this.mayKeepOriginal = false,
    this.action,
    this.captionHelper,
    this.oneTime,
  });

  /// Disposed with this page.
  final ui.Image image;
  final bool square;
  final bool mayKeepOriginal;
  final String? action;
  final CaptionHelper? captionHelper;

  /// Null hides the view-once switch.
  final bool? oneTime;

  @override
  State<PictureEditor> createState() => _PictureEditorState();
}

class _PictureEditorState extends State<PictureEditor> {
  static const _colors = [
    Color(0xFFE53935),
    Color(0xFFFFEB3B),
    Color(0xFF43A047),
    Color(0xFF2196F3),
    Color(0xFF9C27B0),
    Color(0xFFFFFFFF),
    Color(0xFF000000),
  ];
  static const _ratios = <(String, double)>[
    ('1:1', 1),
    ('4:3', 4 / 3),
    ('3:4', 3 / 4),
    ('16:9', 16 / 9),
    ('9:16', 9 / 16),
  ];
  static const _minCrop = .08;

  late PictureEdit _edit = widget.square
      ? PictureEdit(crop: const PictureEdit().cropOf(widget.image, 1))
      : const PictureEdit();
  final _caption = TextEditingController();
  final _captionFocus = FocusNode();
  bool _drawing = false;
  bool _high = false;
  late bool _oneTime = widget.oneTime ?? false;
  Color _color = _colors.first;
  double _width = .012;
  List<Offset>? _line;
  Offset? _grip; // which part of the crop is dragged, or zero for all of it

  @override
  void dispose() {
    widget.image.dispose();
    _caption.dispose();
    _captionFocus.dispose();
    super.dispose();
  }

  Rect _fit(Size box) {
    final size = applyBoxFit(
      BoxFit.contain,
      _edit.sizeOf(widget.image),
      box,
    ).destination;
    return Alignment.center.inscribe(size, Offset.zero & box);
  }

  Offset _share(Offset point, Rect shown) => Offset(
    ((point.dx - shown.left) / shown.width).clamp(0, 1),
    ((point.dy - shown.top) / shown.height).clamp(0, 1),
  );

  void _start(Offset point, Rect shown) {
    final share = _share(point, shown);
    if (_drawing) {
      setState(() => _line = [share]);
      return;
    }
    final crop = _edit.crop;
    final reach = 36 / shown.shortestSide;
    for (final corner in const [
      Offset(-1, -1),
      Offset(1, -1),
      Offset(-1, 1),
      Offset(1, 1),
    ]) {
      final at = Offset(
        corner.dx < 0 ? crop.left : crop.right,
        corner.dy < 0 ? crop.top : crop.bottom,
      );
      if ((at - share).distance < reach) {
        _grip = corner;
        return;
      }
    }
    _grip = crop.contains(share) ? Offset.zero : null;
  }

  void _move(Offset point, Offset delta, Rect shown) {
    if (_line case final line?) {
      setState(() => line.add(_share(point, shown)));
      return;
    }
    final grip = _grip;
    if (grip == null) return;
    final crop = _edit.crop;
    final share = Offset(delta.dx / shown.width, delta.dy / shown.height);
    Rect next;
    if (grip == Offset.zero) {
      next = crop.shift(
        Offset(
          share.dx.clamp(-crop.left, 1 - crop.right),
          share.dy.clamp(-crop.top, 1 - crop.bottom),
        ),
      );
    } else {
      final at = _share(point, shown);
      next = Rect.fromLTRB(
        grip.dx < 0 ? math.min(at.dx, crop.right - _minCrop) : crop.left,
        grip.dy < 0 ? math.min(at.dy, crop.bottom - _minCrop) : crop.top,
        grip.dx > 0 ? math.max(at.dx, crop.left + _minCrop) : crop.right,
        grip.dy > 0 ? math.max(at.dy, crop.top + _minCrop) : crop.bottom,
      );
      if (widget.square) next = _squared(next, grip);
    }
    setState(() => _edit = _edit.copyWith(crop: next));
  }

  /// Keeps the side opposite of the dragged corner.
  Rect _squared(Rect crop, Offset grip) {
    final size = _edit.sizeOf(widget.image);
    final side = math.min(crop.width * size.width, crop.height * size.height);
    final width = side / size.width;
    final height = side / size.height;
    return Rect.fromLTWH(
      grip.dx < 0 ? crop.right - width : crop.left,
      grip.dy < 0 ? crop.bottom - height : crop.top,
      width,
      height,
    );
  }

  void _end() {
    _grip = null;
    final line = _line;
    if (line == null) return;
    setState(() {
      _line = null;
      _edit = _edit.copyWith(
        strokes: [
          ..._edit.strokes,
          (points: line, color: _color, width: _width),
        ],
      );
    });
  }

  void _done({bool original = false}) {
    Navigator.pop<PictureEditorResult>(context, (
      edit: _edit,
      original: original,
      high: _high,
      caption: _caption.text.trim(),
      oneTime: _oneTime,
    ));
  }

  @override
  Widget build(BuildContext context) {
    final strings = AppLocalizations.of(context);
    final colors = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(
        actions: [
          if (widget.mayKeepOriginal)
            IconButton(
              key: const ValueKey('editor-quality'),
              isSelected: _high,
              tooltip: strings.editorHigh,
              onPressed: () => setState(() => _high = !_high),
              icon: const Icon(Icons.sd_outlined),
              selectedIcon: const Icon(Icons.hd_rounded),
            ),
          IconButton(
            key: const ValueKey('editor-turn'),
            tooltip: strings.editorTurn,
            onPressed: () => setState(() => _edit = _edit.turned(widget.image)),
            icon: const Icon(Icons.rotate_right_rounded),
          ),
          IconButton(
            key: const ValueKey('editor-draw'),
            isSelected: _drawing,
            tooltip: strings.editorDraw,
            onPressed: () => setState(() => _drawing = !_drawing),
            icon: const Icon(Icons.brush_outlined),
            selectedIcon: Icon(Icons.brush_rounded, color: colors.primary),
          ),
          IconButton(
            key: const ValueKey('editor-undo'),
            tooltip: strings.editorUndo,
            onPressed: _edit.strokes.isEmpty
                ? null
                : () => setState(
                    () => _edit = _edit.copyWith(
                      strokes: [..._edit.strokes]..removeLast(),
                    ),
                  ),
            icon: const Icon(Icons.undo_rounded),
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
                      key: const ValueKey('editor-picture'),
                      onPanStart: (d) => _start(d.localPosition, shown),
                      onPanUpdate: (d) =>
                          _move(d.localPosition, d.delta, shown),
                      onPanEnd: (_) => _end(),
                      onPanCancel: _end,
                      child: CustomPaint(
                        size: Size.infinite,
                        painter: _EditorPainter(
                          widget.image,
                          _line == null
                              ? _edit
                              : _edit.copyWith(
                                  strokes: [
                                    ..._edit.strokes,
                                    (
                                      points: [..._line!],
                                      color: _color,
                                      width: _width,
                                    ),
                                  ],
                                ),
                          shown,
                          frame: !_drawing,
                          color: colors.primary,
                        ),
                      ),
                    );
                  },
                ),
              ),
            ),
            SizedBox(
              height: 52,
              child: _drawing
                  ? _pens(context)
                  : widget.square
                  ? null
                  : _crops(strings),
            ),
            // A picture to send may have a caption.
            if (widget.mayKeepOriginal)
              ?widget.captionHelper?.call(_caption, _captionFocus),
            if (widget.mayKeepOriginal)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12),
                child: TextField(
                  enableIMEPersonalizedLearning: !KeyboardPrivacyScope.of(
                    context,
                  ).enabled,
                  key: const ValueKey('editor-caption'),
                  controller: _caption,
                  focusNode: _captionFocus,
                  maxLength: 1000,
                  minLines: 1,
                  maxLines: 3,
                  textCapitalization: TextCapitalization.sentences,
                  decoration: InputDecoration(
                    hintText: strings.editorCaption,
                    counterText: '',
                    suffixIcon: widget.oneTime == null
                        ? null
                        : ViewOnceButton(
                            key: const ValueKey('editor-one-time'),
                            value: _oneTime,
                            onChanged: (value) =>
                                setState(() => _oneTime = value),
                          ),
                  ),
                ),
              ),
            Padding(
              padding: const EdgeInsets.all(12),
              child: OverflowBar(
                alignment: MainAxisAlignment.end,
                spacing: 8,
                children: [
                  if (widget.mayKeepOriginal)
                    TextButton(
                      key: const ValueKey('editor-original'),
                      onPressed: _edit.isEmpty
                          ? () => _done(original: true)
                          : null,
                      child: Text(strings.editorOriginal),
                    ),
                  FilledButton(
                    key: const ValueKey('editor-done'),
                    onPressed: _done,
                    child: Text(widget.action ?? strings.editorDone),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _crops(AppLocalizations strings) => ListView(
    scrollDirection: Axis.horizontal,
    padding: const EdgeInsets.symmetric(horizontal: 12),
    children: [
      ActionChip(
        key: const ValueKey('editor-whole'),
        label: Text(strings.editorWhole),
        onPressed: () => setState(
          () => _edit = _edit.copyWith(crop: const Rect.fromLTRB(0, 0, 1, 1)),
        ),
      ),
      for (final (label, ratio) in _ratios)
        Padding(
          padding: const EdgeInsetsDirectional.only(start: 8),
          child: ActionChip(
            label: Text(label),
            onPressed: () => setState(
              () => _edit = _edit.copyWith(
                crop: _edit.cropOf(widget.image, ratio),
              ),
            ),
          ),
        ),
    ],
  );

  Widget _pens(BuildContext context) => Row(
    children: [
      const SizedBox(width: 12),
      for (final (index, color) in _colors.indexed)
        Semantics(
          button: true,
          selected: color == _color,
          label: '${AppLocalizations.of(context).editorColor} ${index + 1}',
          child: InkResponse(
            radius: 20,
            onTap: () => setState(() => _color = color),
            child: Container(
              width: 28,
              height: 28,
              margin: const EdgeInsets.all(3),
              decoration: BoxDecoration(
                color: color,
                shape: BoxShape.circle,
                border: Border.all(
                  width: color == _color ? 4 : 1,
                  color: color == _color
                      ? Theme.of(context).colorScheme.primary
                      : Theme.of(context).colorScheme.outline,
                ),
              ),
            ),
          ),
        ),
      Expanded(
        child: Slider(
          value: _width,
          min: .004,
          max: .06,
          semanticFormatterCallback: (value) => '${(value * 100).round()}%',
          onChanged: (value) => setState(() => _width = value),
        ),
      ),
    ],
  );
}

class _EditorPainter extends CustomPainter {
  const _EditorPainter(
    this.image,
    this.edit,
    this.shown, {
    required this.frame,
    required this.color,
  });

  final ui.Image image;
  final PictureEdit edit;
  final Rect shown;
  final bool frame;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    edit.paint(canvas, image, shown);
    final crop = Rect.fromLTRB(
      shown.left + edit.crop.left * shown.width,
      shown.top + edit.crop.top * shown.height,
      shown.left + edit.crop.right * shown.width,
      shown.top + edit.crop.bottom * shown.height,
    );
    canvas.drawPath(
      Path.combine(
        PathOperation.difference,
        Path()..addRect(shown),
        Path()..addRect(crop),
      ),
      Paint()..color = const Color(0xA0000000),
    );
    if (!frame) return;
    final line = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2;
    canvas.drawRect(crop, line);
    for (final corner in [
      crop.topLeft,
      crop.topRight,
      crop.bottomLeft,
      crop.bottomRight,
    ]) {
      canvas.drawCircle(corner, 8, Paint()..color = color);
    }
  }

  @override
  bool shouldRepaint(_EditorPainter old) =>
      old.edit != edit || old.shown != shown || old.frame != frame;
}
