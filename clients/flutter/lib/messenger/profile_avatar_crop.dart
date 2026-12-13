import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';

import '../l10n/app_localizations.dart';

/// Lets the user move and zoom a picture under a circle, then gives the
/// circle's square as a 512 px PNG.
class ProfileAvatarCropPage extends StatefulWidget {
  const ProfileAvatarCropPage({super.key, required this.bytes});

  final Uint8List bytes;

  @override
  State<ProfileAvatarCropPage> createState() => _ProfileAvatarCropPageState();
}

/// Where the picture is under the circle: [zoom] from 1, where it just covers
/// the circle, and [shift] of its middle from the circle's, in circles.
@visibleForTesting
typedef AvatarCrop = ({double zoom, Offset shift});

/// The part of a [picture] that the circle of [crop] covers, in its pixels.
@visibleForTesting
Rect avatarSource(Size picture, AvatarCrop crop) {
  // Pixels of the picture across the circle.
  final side = picture.shortestSide / crop.zoom;
  return Rect.fromCenter(
    center: picture.center(Offset.zero) - crop.shift * side,
    width: side,
    height: side,
  );
}

/// [crop] with the circle kept inside the picture.
@visibleForTesting
AvatarCrop keepInside(Size picture, AvatarCrop crop) {
  final zoom = crop.zoom.clamp(1.0, maxAvatarZoom);
  // The picture's size, in circles.
  final x = (picture.width / picture.shortestSide * zoom - 1) / 2;
  final y = (picture.height / picture.shortestSide * zoom - 1) / 2;
  return (
    zoom: zoom,
    shift: Offset(crop.shift.dx.clamp(-x, x), crop.shift.dy.clamp(-y, y)),
  );
}

@visibleForTesting
const maxAvatarZoom = 5.0;

class _ProfileAvatarCropPageState extends State<ProfileAvatarCropPage> {
  ui.Image? _image;
  AvatarCrop _crop = (zoom: 1, shift: Offset.zero);
  AvatarCrop _start = (zoom: 1, shift: Offset.zero);
  Offset _startFocal = Offset.zero;
  bool _saving = false;

  /// The circle's side on the screen, from the last layout.
  double _side = 1;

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

  Size get _size => Size(_image!.width.toDouble(), _image!.height.toDouble());

  /// [point] from the middle of the circle, in circles.
  Offset _circles(Offset point, Size area) =>
      (point - area.center(Offset.zero)) / _side;

  void _onScaleStart(ScaleStartDetails details, Size area) {
    _start = _crop;
    _startFocal = _circles(details.localFocalPoint, area);
  }

  void _onScaleUpdate(ScaleUpdateDetails details, Size area) {
    if (_image == null) return;
    final zoom = (_start.zoom * details.scale).clamp(1.0, maxAvatarZoom);
    final focal = _circles(details.localFocalPoint, area);
    // The point under the fingers stays under them.
    final shift = (_start.shift - _startFocal) * (zoom / _start.zoom) + focal;
    setState(() => _crop = keepInside(_size, (zoom: zoom, shift: shift)));
  }

  void _zoomTo(double zoom, {Offset focal = Offset.zero}) {
    if (_image == null) return;
    final next = zoom.clamp(1.0, maxAvatarZoom);
    final shift = (_crop.shift - focal) * (next / _crop.zoom) + focal;
    setState(() => _crop = keepInside(_size, (zoom: next, shift: shift)));
  }

  Future<void> _finish() async {
    final image = _image;
    if (image == null || _saving) return;
    setState(() => _saving = true);
    try {
      final recorder = ui.PictureRecorder();
      const side = 512;
      Canvas(recorder).drawImageRect(
        image,
        avatarSource(_size, _crop),
        Rect.fromLTWH(0, 0, side.toDouble(), side.toDouble()),
        Paint()..filterQuality = FilterQuality.high,
      );
      final picture = recorder.endRecording();
      final output = await picture.toImage(side, side);
      picture.dispose();
      final data = await output.toByteData(format: ui.ImageByteFormat.png);
      output.dispose();
      if (!mounted || data == null) return;
      Navigator.of(context).pop(data.buffer.asUint8List());
    } catch (_) {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final strings = AppLocalizations.of(context);
    final image = _image;
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        foregroundColor: Colors.white,
        leading: IconButton(
          tooltip: MaterialLocalizations.of(context).cancelButtonLabel,
          onPressed: _saving ? null : () => Navigator.pop(context),
          icon: const Icon(Icons.close_rounded),
        ),
        titleSpacing: 0,
        title: Text(
          strings.profileCropTitle,
          style: const TextStyle(color: Colors.white),
        ),
        actions: [
          TextButton(
            key: const ValueKey('profile-crop-done'),
            style: TextButton.styleFrom(foregroundColor: Colors.white),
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
        child: Column(
          children: [
            Expanded(
              child: image == null
                  ? const Center(child: CircularProgressIndicator())
                  : LayoutBuilder(
                      builder: (context, constraints) {
                        final area = constraints.biggest;
                        _side = math.max(1, area.shortestSide - 32);
                        return Listener(
                          // A mouse wheel zooms where the pointer is.
                          onPointerSignal: (event) {
                            if (event is! PointerScrollEvent) return;
                            _zoomTo(
                              _crop.zoom *
                                  math.pow(2, -event.scrollDelta.dy / 400),
                              focal: _circles(event.localPosition, area),
                            );
                          },
                          child: GestureDetector(
                            key: const ValueKey('profile-crop-canvas'),
                            behavior: HitTestBehavior.opaque,
                            onScaleStart: (details) =>
                                _onScaleStart(details, area),
                            onScaleUpdate: (details) =>
                                _onScaleUpdate(details, area),
                            child: ClipRect(
                              child: CustomPaint(
                                size: area,
                                painter: _CropPainter(
                                  image: image,
                                  crop: _crop,
                                  side: _side,
                                ),
                              ),
                            ),
                          ),
                        );
                      },
                    ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
              child: Row(
                children: [
                  const Icon(Icons.zoom_out_rounded, color: Colors.white70),
                  Expanded(
                    child: Slider(
                      key: const ValueKey('profile-crop-zoom'),
                      min: 1,
                      max: maxAvatarZoom,
                      value: _crop.zoom,
                      onChanged: image == null ? null : _zoomTo,
                    ),
                  ),
                  const Icon(Icons.zoom_in_rounded, color: Colors.white70),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// The picture, darkened outside the circle in the middle.
class _CropPainter extends CustomPainter {
  const _CropPainter({
    required this.image,
    required this.crop,
    required this.side,
  });

  final ui.Image image;
  final AvatarCrop crop;
  final double side;

  @override
  void paint(Canvas canvas, Size size) {
    final picture = Size(image.width.toDouble(), image.height.toDouble());
    final circle = Rect.fromCenter(
      center: size.center(Offset.zero),
      width: side,
      height: side,
    );
    final scale = side * crop.zoom / picture.shortestSide;
    canvas.drawImageRect(
      image,
      Offset.zero & picture,
      Rect.fromCenter(
        center: circle.center + crop.shift * side,
        width: picture.width * scale,
        height: picture.height * scale,
      ),
      Paint()..filterQuality = FilterQuality.medium,
    );

    final round = Path()..addOval(circle);
    canvas.drawPath(
      Path()
        ..fillType = PathFillType.evenOdd
        ..addRect(Offset.zero & size)
        ..addPath(round, Offset.zero),
      Paint()..color = const Color(0xb0000000),
    );
    final grid = Paint()
      ..color = const Color(0x55ffffff)
      ..strokeWidth = 1;
    canvas.save();
    canvas.clipPath(round);
    for (var i = 1; i < 3; i++) {
      final x = circle.left + side * i / 3;
      final y = circle.top + side * i / 3;
      canvas.drawLine(Offset(x, circle.top), Offset(x, circle.bottom), grid);
      canvas.drawLine(Offset(circle.left, y), Offset(circle.right, y), grid);
    }
    canvas.restore();
    canvas.drawOval(
      circle,
      Paint()
        ..color = Colors.white
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2,
    );
  }

  @override
  bool shouldRepaint(covariant _CropPainter old) =>
      image != old.image || crop != old.crop || side != old.side;
}
