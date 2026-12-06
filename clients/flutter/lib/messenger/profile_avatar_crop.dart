import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';

import '../l10n/app_localizations.dart';

/// Lets the user pan and zoom an image, then exports the circular avatar crop.
class ProfileAvatarCropPage extends StatefulWidget {
  const ProfileAvatarCropPage({super.key, required this.bytes});

  final Uint8List bytes;

  @override
  State<ProfileAvatarCropPage> createState() => _ProfileAvatarCropPageState();
}

class _ProfileAvatarCropPageState extends State<ProfileAvatarCropPage> {
  ui.Image? _image;
  double _scale = 1;
  double _startScale = 1;
  Offset _offset = Offset.zero;
  Offset _startOffset = Offset.zero;
  Offset _startFocalPoint = Offset.zero;
  bool _saving = false;
  double _cropSide = 1;

  @override
  void initState() {
    super.initState();
    ui.decodeImageFromList(widget.bytes, (image) {
      if (!mounted) {
        image.dispose();
        return;
      }
      setState(() => _image = image);
    });
  }

  @override
  void dispose() {
    _image?.dispose();
    super.dispose();
  }

  void _onScaleStart(ScaleStartDetails details, double side) {
    _cropSide = side;
    _startScale = _scale;
    _startOffset = _offset;
    _startFocalPoint = details.localFocalPoint;
  }

  void _onScaleUpdate(ScaleUpdateDetails details, double side) {
    final image = _image;
    if (image == null) return;
    final fit = _fitScale(image, side);
    final nextScale = (_startScale * details.scale).clamp(1.0, 5.0);
    final dimensions = _drawnSize(image, side, fit * nextScale);
    final maxX = (dimensions.width - side) / 2;
    final maxY = (dimensions.height - side) / 2;
    setState(() {
      _cropSide = side;
      _scale = nextScale;
      _offset = Offset(
        (_startOffset.dx + details.localFocalPoint.dx - _startFocalPoint.dx)
            .clamp(-maxX, maxX),
        (_startOffset.dy + details.localFocalPoint.dy - _startFocalPoint.dy)
            .clamp(-maxY, maxY),
      );
    });
  }

  Future<void> _finish() async {
    final image = _image;
    if (image == null || _saving) return;
    setState(() => _saving = true);
    try {
      final side = _cropSide > 1
          ? _cropSide
          : MediaQuery.sizeOf(context).width.clamp(1.0, 720.0);
      final sourceRect = _sourceRect(image, side);
      final recorder = ui.PictureRecorder();
      final canvas = Canvas(recorder);
      const outputSide = 512.0;
      canvas.drawImageRect(
        image,
        sourceRect,
        const Rect.fromLTWH(0, 0, outputSide, outputSide),
        Paint()..filterQuality = FilterQuality.high,
      );
      final picture = recorder.endRecording();
      final output = await picture.toImage(512, 512);
      picture.dispose();
      final data = await output.toByteData(format: ui.ImageByteFormat.png);
      output.dispose();
      if (!mounted || data == null) return;
      Navigator.of(context).pop(data.buffer.asUint8List());
    } catch (_) {
      if (mounted) setState(() => _saving = false);
    }
  }

  Rect _sourceRect(ui.Image image, double side) {
    final fit = _fitScale(image, side);
    final factor = fit * _scale;
    final sourceSide = side / factor;
    final left = (image.width - sourceSide) / 2 - _offset.dx / factor;
    final top = (image.height - sourceSide) / 2 - _offset.dy / factor;
    return Rect.fromLTWH(left, top, sourceSide, sourceSide);
  }

  @override
  Widget build(BuildContext context) {
    final strings = AppLocalizations.of(context);
    final image = _image;
    return Scaffold(
      appBar: AppBar(
        leading: IconButton(
          tooltip: MaterialLocalizations.of(context).cancelButtonLabel,
          onPressed: _saving ? null : () => Navigator.pop(context),
          icon: const Icon(Icons.close_rounded),
        ),
        title: Text(strings.profileCropTitle),
        actions: [
          TextButton(
            key: const ValueKey('profile-crop-done'),
            onPressed: image == null || _saving ? null : _finish,
            child: _saving
                ? const SizedBox.square(
                    dimension: 20,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : Text(strings.profileCropDone),
          ),
        ],
      ),
      body: SafeArea(
        child: LayoutBuilder(
          builder: (context, constraints) {
            final side = constraints.maxWidth < constraints.maxHeight
                ? constraints.maxWidth
                : constraints.maxHeight;
            return Column(
              children: [
                Expanded(
                  child: Center(
                    child: image == null
                        ? const CircularProgressIndicator()
                        : GestureDetector(
                            key: const ValueKey('profile-crop-canvas'),
                            behavior: HitTestBehavior.opaque,
                            onScaleStart: (details) =>
                                _onScaleStart(details, side),
                            onScaleUpdate: (details) =>
                                _onScaleUpdate(details, side),
                            child: SizedBox.square(
                              dimension: side,
                              child: Stack(
                                fit: StackFit.expand,
                                children: [
                                  CustomPaint(
                                    painter: _PhotoPainter(
                                      image: image,
                                      scale: _scale,
                                      offset: _offset,
                                    ),
                                  ),
                                  const IgnorePointer(
                                    child: CustomPaint(painter: _CropMask()),
                                  ),
                                ],
                              ),
                            ),
                          ),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(24, 12, 24, 24),
                  child: Row(
                    children: [
                      const Icon(Icons.zoom_out_rounded),
                      Expanded(
                        child: Slider(
                          min: 1,
                          max: 5,
                          divisions: 40,
                          value: _scale,
                          onChangeStart: (_) {
                            _startScale = _scale;
                            _startOffset = _offset;
                          },
                          onChanged: image == null
                              ? null
                              : (value) {
                                  final current = _image!;
                                  final side = _cropSide > 1
                                      ? _cropSide
                                      : MediaQuery.sizeOf(context).width;
                                  final dimensions = _drawnSize(
                                    current,
                                    side,
                                    value,
                                  );
                                  final maxX = (dimensions.width - side) / 2;
                                  final maxY = (dimensions.height - side) / 2;
                                  setState(() {
                                    _cropSide = side;
                                    _scale = value;
                                    _offset = Offset(
                                      _offset.dx.clamp(-maxX, maxX),
                                      _offset.dy.clamp(-maxY, maxY),
                                    );
                                  });
                                },
                        ),
                      ),
                      const Icon(Icons.zoom_in_rounded),
                    ],
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}

ui.Size _drawnSize(ui.Image image, double side, double scale) {
  final factor = _fitScale(image, side) * scale;
  return ui.Size(image.width * factor, image.height * factor);
}

double _fitScale(ui.Image image, double side) =>
    side / (image.width < image.height ? image.width : image.height);

class _PhotoPainter extends CustomPainter {
  const _PhotoPainter({
    required this.image,
    required this.scale,
    required this.offset,
  });

  final ui.Image image;
  final double scale;
  final Offset offset;

  @override
  void paint(Canvas canvas, Size size) {
    final base = _fitScale(image, size.width) * scale;
    final width = image.width * base;
    final height = image.height * base;
    final destination = Rect.fromLTWH(
      (size.width - width) / 2 + offset.dx,
      (size.height - height) / 2 + offset.dy,
      width,
      height,
    );
    canvas.drawImageRect(
      image,
      Rect.fromLTWH(0, 0, image.width.toDouble(), image.height.toDouble()),
      destination,
      Paint()..filterQuality = FilterQuality.high,
    );
  }

  @override
  bool shouldRepaint(covariant _PhotoPainter oldDelegate) =>
      image != oldDelegate.image ||
      scale != oldDelegate.scale ||
      offset != oldDelegate.offset;
}

class _CropMask extends CustomPainter {
  const _CropMask();

  @override
  void paint(Canvas canvas, Size size) {
    final bounds = Offset.zero & size;
    final circle = Path()..addOval(bounds);
    final outside = Path()
      ..fillType = PathFillType.evenOdd
      ..addRect(bounds)
      ..addPath(circle, Offset.zero);
    canvas.drawPath(outside, Paint()..color = const Color(0xaa000000));

    final grid = Paint()
      ..color = const Color(0x66777777)
      ..strokeWidth = 1;
    canvas.save();
    canvas.clipPath(circle);
    for (var i = 1; i < 3; i++) {
      final offset = size.width * i / 3;
      canvas.drawLine(Offset(offset, 0), Offset(offset, size.height), grid);
      canvas.drawLine(Offset(0, offset), Offset(size.width, offset), grid);
    }
    canvas.restore();
    canvas.drawOval(
      bounds,
      Paint()
        ..color = const Color(0x99ffffff)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.5,
    );
  }

  @override
  bool shouldRepaint(covariant _CropMask oldDelegate) => false;
}
