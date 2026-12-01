import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/painting.dart';

import '../profile/picture_limits.dart';

/// A line drawn on the picture. Points and width are shares of its sides.
typedef Stroke = ({List<Offset> points, Color color, double width});

/// Decodes a picture, upright, with its longer side at most [side].
Future<ui.Image?> decodePicture(Uint8List data, {int side = 2048}) async {
  if (!await pictureFits(data)) return null;
  ui.ImmutableBuffer? buffer;
  ui.ImageDescriptor? descriptor;
  ui.Codec? codec;
  try {
    buffer = await ui.ImmutableBuffer.fromUint8List(data);
    descriptor = await ui.ImageDescriptor.encoded(buffer);
    final wide = descriptor.width > descriptor.height;
    final small = math.max(descriptor.width, descriptor.height) <= side;
    codec = await descriptor.instantiateCodec(
      targetWidth: small || !wide ? null : side,
      targetHeight: small || wide ? null : side,
    );
    return (await codec.getNextFrame()).image;
  } catch (_) {
    return null;
  } finally {
    codec?.dispose();
    descriptor?.dispose();
    buffer?.dispose();
  }
}

/// What the user did to a picture. [crop] and [strokes] are in shares of the
/// turned picture.
class PictureEdit {
  const PictureEdit({
    this.turns = 0,
    this.crop = const Rect.fromLTRB(0, 0, 1, 1),
    this.strokes = const [],
  });

  /// Quarter turns clockwise.
  final int turns;
  final Rect crop;
  final List<Stroke> strokes;

  bool get isEmpty =>
      turns == 0 &&
      strokes.isEmpty &&
      crop == const Rect.fromLTRB(0, 0, 1, 1);

  Size sizeOf(ui.Image image) => turns.isEven
      ? Size(image.width.toDouble(), image.height.toDouble())
      : Size(image.height.toDouble(), image.width.toDouble());

  PictureEdit copyWith({Rect? crop, List<Stroke>? strokes}) => PictureEdit(
    turns: turns,
    crop: crop ?? this.crop,
    strokes: strokes ?? this.strokes,
  );

  /// Turns everything by a quarter, with the lines and the crop.
  PictureEdit turned(ui.Image image) {
    final size = sizeOf(image);
    Offset turn(Offset p) => Offset(1 - p.dy, p.dx);
    return PictureEdit(
      turns: (turns + 1) % 4,
      crop: Rect.fromPoints(turn(crop.topLeft), turn(crop.bottomRight)),
      strokes: [
        for (final s in strokes)
          (
            points: [for (final p in s.points) turn(p)],
            color: s.color,
            // Widths are shares of the width, which is now the height.
            width: s.width * size.width / size.height,
          ),
      ],
    );
  }

  /// The largest centered crop with [ratio] of width to height.
  Rect cropOf(ui.Image image, double ratio) {
    final size = sizeOf(image);
    final current = size.width / size.height;
    final width = current > ratio ? ratio / current : 1.0;
    final height = current > ratio ? 1.0 : current / ratio;
    return Rect.fromCenter(
      center: const Offset(.5, .5),
      width: width,
      height: height,
    );
  }

  /// Paints the whole turned picture into [into].
  void paint(ui.Canvas canvas, ui.Image image, Rect into) {
    canvas.save();
    canvas.clipRect(into);
    canvas.translate(into.center.dx, into.center.dy);
    canvas.rotate(turns * math.pi / 2);
    final width = turns.isEven ? into.width : into.height;
    final height = turns.isEven ? into.height : into.width;
    canvas.drawImageRect(
      image,
      Rect.fromLTWH(0, 0, image.width.toDouble(), image.height.toDouble()),
      Rect.fromCenter(center: Offset.zero, width: width, height: height),
      Paint()..filterQuality = FilterQuality.medium,
    );
    canvas.restore();
    canvas.save();
    canvas.clipRect(into);
    for (final stroke in strokes) {
      final paint = Paint()
        ..color = stroke.color
        ..strokeWidth = stroke.width * into.width
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round
        ..style = PaintingStyle.stroke;
      Offset at(Offset p) =>
          into.topLeft + Offset(p.dx * into.width, p.dy * into.height);
      final path = Path()..moveTo(at(stroke.points.first).dx, at(stroke.points.first).dy);
      for (final p in stroke.points) {
        path.lineTo(at(p).dx, at(p).dy);
      }
      canvas.drawPath(path, paint);
    }
    canvas.restore();
  }

  /// The result as PNG, its longer side at most [side].
  Future<Uint8List> render(ui.Image image, int side) async {
    final size = sizeOf(image);
    final area = Size(size.width * crop.width, size.height * crop.height);
    final scale = math.min(1.0, side / area.longestSide);
    final width = math.max(1, (area.width * scale).round());
    final height = math.max(1, (area.height * scale).round());
    final recorder = ui.PictureRecorder();
    final full = Size(width / crop.width, height / crop.height);
    paint(
      ui.Canvas(recorder),
      image,
      Rect.fromLTWH(
        -crop.left * full.width,
        -crop.top * full.height,
        full.width,
        full.height,
      ),
    );
    final picture = recorder.endRecording();
    final result = await picture.toImage(width, height);
    picture.dispose();
    try {
      final png = await result.toByteData(format: ui.ImageByteFormat.png);
      return png!.buffer.asUint8List();
    } finally {
      result.dispose();
    }
  }
}
