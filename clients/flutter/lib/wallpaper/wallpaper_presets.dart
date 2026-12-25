import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';

/// Bundled chat backgrounds. Each one is drawn by code, so it stays sharp at
/// any size and adds no assets to the app.
enum WallpaperPreset {
  aurora,
  siesta,
  lagoon,
  meadow,
  geometry,
  nocturne,
  terrazzo,
  zen,
}

/// Draws [preset] over [size].
void paintWallpaperPreset(Canvas canvas, Size size, WallpaperPreset preset) {
  switch (preset) {
    case WallpaperPreset.aurora:
      _paintAurora(canvas, size);
    case WallpaperPreset.siesta:
      _paintSiesta(canvas, size);
    case WallpaperPreset.lagoon:
      _paintLagoon(canvas, size);
    case WallpaperPreset.meadow:
      _paintMeadow(canvas, size);
    case WallpaperPreset.geometry:
      _paintGeometry(canvas, size);
    case WallpaperPreset.nocturne:
      _paintNocturne(canvas, size);
    case WallpaperPreset.terrazzo:
      _paintTerrazzo(canvas, size);
    case WallpaperPreset.zen:
      _paintZen(canvas, size);
  }
}

/// Renders [preset] to PNG bytes of [size].
Future<Uint8List> renderWallpaperPreset(
  WallpaperPreset preset,
  Size size,
) async {
  final recorder = ui.PictureRecorder();
  paintWallpaperPreset(Canvas(recorder), size, preset);
  final picture = recorder.endRecording();
  final image = await picture.toImage(size.width.round(), size.height.round());
  picture.dispose();
  final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
  image.dispose();
  return bytes!.buffer.asUint8List();
}

class WallpaperPresetPainter extends CustomPainter {
  const WallpaperPresetPainter(this.preset);

  final WallpaperPreset preset;

  @override
  void paint(Canvas canvas, Size size) =>
      paintWallpaperPreset(canvas, size, preset);

  @override
  bool shouldRepaint(WallpaperPresetPainter oldDelegate) =>
      oldDelegate.preset != preset;
}

void _linear(
  Canvas canvas,
  Size size,
  List<Color> colors, {
  Alignment begin = Alignment.topCenter,
  Alignment end = Alignment.bottomCenter,
}) {
  final rect = Offset.zero & size;
  canvas.drawRect(
    rect,
    Paint()
      ..shader = LinearGradient(
        begin: begin,
        end: end,
        colors: colors,
      ).createShader(rect),
  );
}

void _glow(Canvas canvas, Offset center, double radius, Color color) {
  final rect = Rect.fromCircle(center: center, radius: radius);
  canvas.drawRect(
    rect,
    Paint()
      ..shader = RadialGradient(colors: [color, color.withValues(alpha: 0)])
          .createShader(rect),
  );
}

void _paintAurora(Canvas canvas, Size size) {
  final w = size.width;
  final h = size.height;
  _linear(canvas, size, const [
    Color(0xFF071620),
    Color(0xFF0A2530),
    Color(0xFF0C1833),
  ]);
  _glow(canvas, Offset(w * .28, h * .24), w * .8, const Color(0x992DD4A7));
  _glow(canvas, Offset(w * .82, h * .5), w * .75, const Color(0x6622D3EE));
  _glow(canvas, Offset(w * .55, h * .86), w * .85, const Color(0x667C6CF6));

  Path band(double y0, double y1, double y2, double y3) {
    final thick = w * .22;
    return Path()
      ..moveTo(-w * .1, h * y0)
      ..cubicTo(w * .25, h * y1, w * .55, h * y2, w * 1.12, h * y3)
      ..relativeLineTo(0, thick)
      ..cubicTo(
        w * .55,
        h * y2 + thick,
        w * .25,
        h * y1 + thick,
        -w * .1,
        h * y0 + thick,
      )
      ..close();
  }

  final blur = w * .035;
  canvas.drawPath(
    band(.18, .04, .38, .14),
    Paint()
      ..shader = const LinearGradient(
        begin: Alignment.centerLeft,
        end: Alignment.centerRight,
        colors: [
          Color(0x002DD4A7),
          Color(0x882DD4A7),
          Color(0x5522D3EE),
          Color(0x00818CF8),
        ],
      ).createShader(Offset.zero & size)
      ..maskFilter = ui.MaskFilter.blur(ui.BlurStyle.normal, blur),
  );
  canvas.drawPath(
    band(.44, .34, .58, .46),
    Paint()
      ..shader = const LinearGradient(
        begin: Alignment.centerLeft,
        end: Alignment.centerRight,
        colors: [
          Color(0x007C6CF6),
          Color(0x6658E1C8),
          Color(0x7722D3EE),
          Color(0x0060A5FA),
        ],
      ).createShader(Offset.zero & size)
      ..maskFilter = ui.MaskFilter.blur(ui.BlurStyle.normal, blur),
  );

  final rnd = math.Random(7);
  for (var i = 0; i < 46; i++) {
    canvas.drawCircle(
      Offset(rnd.nextDouble() * w, rnd.nextDouble() * h * .72),
      w * (.0018 + rnd.nextDouble() * .0028),
      Paint()
        ..color = Color.fromRGBO(255, 255, 255, .15 + rnd.nextDouble() * .5),
    );
  }
}

void _paintSiesta(Canvas canvas, Size size) {
  final w = size.width;
  final h = size.height;
  _linear(canvas, size, const [
    Color(0xFFF7D7B8),
    Color(0xFFF2AE8A),
    Color(0xFFD97757),
  ]);
  _glow(canvas, Offset(w * .68, h * .27), w * .55, const Color(0xBBFFE9C9));
  canvas.drawCircle(
    Offset(w * .68, h * .27),
    w * .115,
    Paint()..color = const Color(0xFFFFF1D6),
  );

  final cloud = Paint()
    ..color = const Color(0x66FFF4E4)
    ..strokeCap = StrokeCap.round
    ..strokeWidth = w * .022
    ..maskFilter = ui.MaskFilter.blur(ui.BlurStyle.normal, w * .012);
  canvas.drawLine(Offset(w * .12, h * .22), Offset(w * .32, h * .22), cloud);
  canvas.drawLine(Offset(w * .18, h * .25), Offset(w * .28, h * .25), cloud);
  canvas.drawLine(Offset(w * .62, h * .45), Offset(w * .88, h * .45), cloud);

  Path dune(double start, double c1, double c2, double end) => Path()
    ..moveTo(0, h * start)
    ..cubicTo(w * .28, h * c1, w * .52, h * c2, w, h * end)
    ..lineTo(w, h)
    ..lineTo(0, h)
    ..close();

  canvas.drawPath(
    dune(.62, .55, .72, .6),
    Paint()
      ..shader = const LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [Color(0xFFE08A63), Color(0xFFC2604C)],
      ).createShader(Offset.zero & size),
  );
  canvas.drawPath(
    dune(.72, .68, .8, .7),
    Paint()
      ..shader = const LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [Color(0xFFB95150), Color(0xFF8A3849)],
      ).createShader(Offset.zero & size),
  );
  canvas.drawPath(
    dune(.84, .8, .9, .86),
    Paint()..color = const Color(0xFF64263F),
  );
}

void _paintLagoon(Canvas canvas, Size size) {
  final w = size.width;
  final h = size.height;
  _linear(canvas, size, const [
    Color(0xFF052A40),
    Color(0xFF0A5A76),
    Color(0xFF1496AC),
  ]);
  _glow(canvas, Offset(w * .22, h * .18), w * .7, const Color(0x80BFF6F0));
  _glow(canvas, Offset(w * .8, h * .82), w * .7, const Color(0x6638D6C4));

  final center = Offset(w * .5, h * .44);
  for (var i = 0; i < 12; i++) {
    final radius = w * (.1 + i * .075);
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = w * (i.isEven ? .006 : .0035)
      ..color = Color.fromRGBO(255, 255, 255, i.isEven ? .10 : .055);
    final c = Offset(
      center.dx + math.sin(i * 1.3) * w * .02,
      center.dy + math.cos(i * 1.7) * h * .018,
    );
    canvas.drawOval(
      Rect.fromCenter(center: c, width: radius * 2, height: radius * 1.55),
      paint,
    );
  }

  canvas.drawOval(
    Rect.fromCenter(
      center: Offset(w * .25, h * .62),
      width: w * .7,
      height: h * .32,
    ),
    Paint()
      ..color = const Color(0x22DFFBF7)
      ..maskFilter = ui.MaskFilter.blur(ui.BlurStyle.normal, w * .05),
  );

  final rnd = math.Random(17);
  for (var i = 0; i < 16; i++) {
    final r = w * (.008 + rnd.nextDouble() * .022);
    canvas.drawCircle(
      Offset(rnd.nextDouble() * w, h * (.45 + rnd.nextDouble() * .5)),
      r,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = w * .004
        ..color = Color.fromRGBO(255, 255, 255, .12 + rnd.nextDouble() * .2),
    );
  }
}

void _paintMeadow(Canvas canvas, Size size) {
  final w = size.width;
  final h = size.height;
  _linear(canvas, size, const [
    Color(0xFFF7F7EA),
    Color(0xFFE2EED5),
    Color(0xFFBED8B7),
  ]);
  _glow(canvas, Offset(w * .78, h * .2), w * .42, const Color(0xAAFFF3B8));
  canvas.drawCircle(
    Offset(w * .78, h * .2),
    w * .075,
    Paint()..color = const Color(0xFFF8E9A6),
  );

  final stem = Paint()
    ..style = PaintingStyle.stroke
    ..strokeCap = StrokeCap.round
    ..strokeWidth = w * .008
    ..color = const Color(0x99628F6D);
  final leaf = Paint()..color = const Color(0xAA6C9C79);
  void sprig(
    double x,
    double baseY,
    double tall,
    double lean,
    int leaves,
    int seed,
  ) {
    final rnd = math.Random(seed);
    final start = Offset(w * x, h * baseY);
    final end = Offset(w * (x + lean), h * (baseY - tall));
    final path = Path()
      ..moveTo(start.dx, start.dy)
      ..quadraticBezierTo(
        (start.dx + end.dx) / 2 + w * lean * .5,
        (start.dy + end.dy) / 2,
        end.dx,
        end.dy,
      );
    canvas.drawPath(path, stem);
    for (var i = 0; i < leaves; i++) {
      final t = (i + 1) / (leaves + 1);
      final p = Offset.lerp(start, end, t)!;
      final side = i.isEven ? 1 : -1;
      final length = w * (.045 + rnd.nextDouble() * .02);
      canvas.save();
      canvas.translate(p.dx, p.dy);
      canvas.rotate(side * (.6 + rnd.nextDouble() * .4));
      canvas.drawOval(
        Rect.fromCenter(
          center: Offset(side * length * .9, 0),
          width: length * 2,
          height: length * .9,
        ),
        leaf,
      );
      canvas.restore();
    }
  }

  sprig(.08, .92, .55, .05, 5, 1);
  sprig(.2, .96, .4, -.04, 4, 2);
  sprig(.86, .95, .58, -.06, 5, 3);
  sprig(.96, .9, .38, .03, 3, 4);

  Path hill(double start, double c1, double c2, double end) => Path()
    ..moveTo(0, h * start)
    ..cubicTo(w * .28, h * c1, w * .55, h * c2, w, h * end)
    ..lineTo(w, h)
    ..lineTo(0, h)
    ..close();
  canvas.drawPath(
    hill(.68, .6, .74, .66),
    Paint()..color = const Color(0xCC9CC49A),
  );
  canvas.drawPath(
    hill(.78, .7, .84, .78),
    Paint()..color = const Color(0xDD6E9F7F),
  );
  canvas.drawPath(
    hill(.88, .84, .92, .9),
    Paint()..color = const Color(0xFF3F6F5B),
  );
}

void _paintGeometry(Canvas canvas, Size size) {
  final w = size.width;
  final h = size.height;
  _linear(canvas, size, const [Color(0xFFF7EFE2), Color(0xFFEDE1CE)]);
  canvas.drawCircle(
    Offset(w * .72, h * .24),
    w * .21,
    Paint()..color = const Color(0xFF274C77),
  );
  canvas.drawCircle(
    Offset(w * .26, h * .34),
    w * .11,
    Paint()..color = const Color(0xFFE3B23C),
  );
  canvas.drawRRect(
    RRect.fromRectAndCorners(
      Rect.fromLTWH(w * .12, h * .5, w * .34, h * .58),
      topLeft: Radius.circular(w * .17),
      topRight: Radius.circular(w * .17),
    ),
    Paint()..color = const Color(0xFFD97757),
  );

  final ring = Paint()
    ..color = const Color(0xFF274C77)
    ..style = PaintingStyle.stroke
    ..strokeWidth = w * .018;
  canvas.drawCircle(
    Offset(w * .47, h * .67),
    w * .115,
    Paint()..color = const Color(0xFFF7EFE2),
  );
  canvas.drawCircle(Offset(w * .47, h * .67), w * .115, ring);

  final dome = Path()
    ..moveTo(w * .62, h * .88)
    ..arcTo(
      Rect.fromCircle(center: Offset(w * .78, h * .88), radius: w * .16),
      math.pi,
      math.pi,
      false,
    )
    ..close();
  canvas.drawPath(dome, Paint()..color = const Color(0xFF332E2A));
  canvas.drawRect(
    Rect.fromLTWH(w * .84, h * .34, w * .018, h * .2),
    Paint()..color = const Color(0xFFE3B23C),
  );
  canvas.drawCircle(
    Offset(w * .5, h * .32),
    w * .022,
    Paint()..color = const Color(0xFFD97757),
  );
}

void _paintNocturne(Canvas canvas, Size size) {
  final w = size.width;
  final h = size.height;
  _linear(canvas, size, const [
    Color(0xFF070C1E),
    Color(0xFF12193A),
    Color(0xFF2A2450),
  ]);
  _glow(canvas, Offset(w * .5, h * .62), w * .9, const Color(0x554B3D8F));
  _glow(canvas, Offset(w * .72, h * .26), w * .48, const Color(0x44F0B9D6));

  final rnd = math.Random(19);
  for (var i = 0; i < 70; i++) {
    canvas.drawCircle(
      Offset(rnd.nextDouble() * w, rnd.nextDouble() * h * .7),
      w * (.0015 + rnd.nextDouble() * .003),
      Paint()
        ..color = Color.fromRGBO(255, 248, 230, .2 + rnd.nextDouble() * .65),
    );
  }

  canvas.drawCircle(
    Offset(w * .72, h * .26),
    w * .18,
    Paint()
      ..color = const Color(0x1FF7E5B8)
      ..maskFilter = ui.MaskFilter.blur(ui.BlurStyle.normal, w * .05),
  );
  final moon = Path.combine(
    PathOperation.difference,
    Path()..addOval(
      Rect.fromCircle(center: Offset(w * .72, h * .26), radius: w * .105),
    ),
    Path()..addOval(
      Rect.fromCircle(center: Offset(w * .765, h * .235), radius: w * .095),
    ),
  );
  canvas.drawPath(moon, Paint()..color = const Color(0xFFF4E4B8));

  final trail = Paint()
    ..color = const Color(0x88FFF8E6)
    ..strokeWidth = w * .006
    ..strokeCap = StrokeCap.round;
  canvas.drawLine(Offset(w * .2, h * .15), Offset(w * .34, h * .23), trail);
  canvas.drawCircle(
    Offset(w * .34, h * .23),
    w * .011,
    Paint()..color = const Color(0xDDFFF8E6),
  );

  Path hill(double baseY, double lift, double dip) => Path()
    ..moveTo(0, h * baseY)
    ..cubicTo(w * .25, h * lift, w * .5, h * dip, w, h * (baseY - .03))
    ..lineTo(w, h)
    ..lineTo(0, h)
    ..close();
  canvas.drawPath(
    hill(.78, .68, .86),
    Paint()..color = const Color(0xFF1A1C3E),
  );
  canvas.drawPath(hill(.86, .8, .92), Paint()..color = const Color(0xFF0B0D22));
  canvas.drawPath(hill(.94, .9, .97), Paint()..color = const Color(0xFF04060F));
}

void _paintTerrazzo(Canvas canvas, Size size) {
  final w = size.width;
  final h = size.height;
  _linear(canvas, size, const [Color(0xFFF7F3EA), Color(0xFFEAE4D8)]);
  const pieces = <Color>[
    Color(0xFF9DB8A3),
    Color(0xFFD98C6A),
    Color(0xFF7A9CC6),
    Color(0xFFE3BC6A),
    Color(0xFFD8A2A2),
    Color(0xFF555B60),
    Color(0xFFFFFDF7),
  ];
  final rnd = math.Random(31);
  const cols = 5;
  const rows = 9;
  final cw = w / cols;
  final ch = h / rows;
  for (var row = 0; row < rows; row++) {
    for (var col = 0; col < cols; col++) {
      final count = 1 + rnd.nextInt(2);
      for (var k = 0; k < count; k++) {
        final center = Offset(
          (col + .5 + (rnd.nextDouble() - .5) * .85) * cw,
          (row + .5 + (rnd.nextDouble() - .5) * .85) * ch,
        );
        final rx = w * (.028 + rnd.nextDouble() * .04);
        final ry = rx * (.45 + rnd.nextDouble() * .5);
        final color = pieces[rnd.nextInt(pieces.length)].withValues(
          alpha: .72 + rnd.nextDouble() * .24,
        );
        final paint = Paint()..color = color;
        canvas.save();
        canvas.translate(center.dx, center.dy);
        canvas.rotate(rnd.nextDouble() * math.pi);
        if (rnd.nextBool()) {
          canvas.drawOval(
            Rect.fromCenter(center: Offset.zero, width: rx * 2, height: ry * 2),
            paint,
          );
        } else {
          canvas.drawRRect(
            RRect.fromRectAndRadius(
              Rect.fromCenter(
                center: Offset.zero,
                width: rx * 2,
                height: ry * 1.7,
              ),
              Radius.circular(rx * .45),
            ),
            paint,
          );
        }
        canvas.restore();
      }
    }
  }
  for (var i = 0; i < 120; i++) {
    canvas.drawCircle(
      Offset(rnd.nextDouble() * w, rnd.nextDouble() * h),
      w * (.002 + rnd.nextDouble() * .004),
      Paint()
        ..color = pieces[rnd.nextInt(pieces.length)].withValues(alpha: .55),
    );
  }
}

void _paintZen(Canvas canvas, Size size) {
  final w = size.width;
  final h = size.height;
  _linear(canvas, size, const [
    Color(0xFFF2EBDD),
    Color(0xFFE6DAC4),
    Color(0xFFD6C6AA),
  ]);
  _glow(canvas, Offset(w * .5, h * .42), w * .9, const Color(0x66FFF9EC));

  final center = Offset(w * .5, h * .42);
  canvas.save();
  canvas.clipRect(Offset.zero & size);
  for (var i = 0; i < 26; i++) {
    final r = w * (.08 + i * .055);
    canvas.drawOval(
      Rect.fromCenter(center: center, width: r * 2, height: r * 2 * .92),
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = w * .004
        ..color = Color.fromRGBO(124, 107, 78, i.isEven ? .16 : .1),
    );
  }
  canvas.restore();

  void stone(Offset c, double rw, double rh, Color color, double angle) {
    canvas.save();
    canvas.translate(c.dx, c.dy);
    canvas.rotate(angle);
    canvas.drawOval(
      Rect.fromCenter(
        center: Offset(0, rh * .28),
        width: rw * 2.05,
        height: rh * 2,
      ),
      Paint()
        ..color = const Color(0x331E1A14)
        ..maskFilter = ui.MaskFilter.blur(ui.BlurStyle.normal, w * .02),
    );
    canvas.drawOval(
      Rect.fromCenter(center: Offset.zero, width: rw * 2, height: rh * 2),
      Paint()..color = color,
    );
    canvas.drawArc(
      Rect.fromCenter(center: Offset.zero, width: rw * 1.5, height: rh * 1.5),
      math.pi * 1.05,
      math.pi * .55,
      false,
      Paint()
        ..color = const Color(0x55FFFFFF)
        ..style = PaintingStyle.stroke
        ..strokeWidth = w * .008
        ..strokeCap = StrokeCap.round,
    );
    canvas.restore();
  }

  stone(
    Offset(w * .42, h * .68),
    w * .2,
    w * .15,
    const Color(0xFF666B66),
    -.2,
  );
  stone(
    Offset(w * .64, h * .76),
    w * .14,
    w * .105,
    const Color(0xFF7C8179),
    .26,
  );
  stone(
    Offset(w * .3, h * .82),
    w * .105,
    w * .078,
    const Color(0xFF4E534F),
    .12,
  );

  final moss = Paint()..color = const Color(0xFF7A9068);
  canvas.drawCircle(Offset(w * .38, h * .63), w * .02, moss);
  canvas.drawCircle(Offset(w * .43, h * .61), w * .013, moss);
  canvas.drawCircle(Offset(w * .44, h * .65), w * .016, moss);
}
