import 'dart:ui' as ui;

import 'package:flutter/painting.dart';

/// Paints an isolated, transparent-background animal sticker in a 100-unit
/// coordinate space. The bold cream outline keeps each drawing legible in chat.
void paintFunnyAnimal(ui.Canvas canvas, double side, String id) {
  canvas.save();
  canvas.scale(side / 100);
  final painter = _AnimalPainter(canvas);
  switch (id) {
    case 'smug_cat':
      painter.cat(smug: true);
      break;
    case 'startled_hamster':
      painter.hamster();
      break;
    case 'orange_capybara':
      painter.capybara();
      break;
    case 'scheming_raccoon':
      painter.raccoon();
      break;
    case 'smug_shiba':
      painter.shiba();
      break;
    case 'peace_sloth':
      painter.sloth();
      break;
    case 'crying_cat':
      painter.cat(crying: true);
      break;
    case 'grumpy_bunny':
      painter.bunny();
      break;
    case 'cool_duck':
      painter.duck();
      break;
    case 'silly_opossum':
      painter.opossum();
      break;
    case 'bashful_otter':
      painter.otter();
      break;
    case 'facepalm_fox':
      painter.fox();
      break;
    case 'sleepy_frog':
      painter.frog();
      break;
    case 'surprised_red_panda':
      painter.redPanda();
      break;
    case 'sleepy_bear':
      painter.bear();
      break;
  }
  canvas.restore();
}

const _white = Color(0xffffffff);
const _ink = Color(0xff493126);
const _cream = Color(0xfffff8eb);
const _blush = Color(0xffe88979);

class _AnimalPainter {
  _AnimalPainter(this.canvas);

  final ui.Canvas canvas;
  final _edge = Paint()
    ..color = _cream
    ..style = PaintingStyle.stroke
    ..strokeWidth = 9
    ..strokeJoin = StrokeJoin.round
    ..strokeCap = StrokeCap.round;
  final _outline = Paint()
    ..color = _ink
    ..style = PaintingStyle.stroke
    ..strokeWidth = 2.8
    ..strokeJoin = StrokeJoin.round
    ..strokeCap = StrokeCap.round;
  final _fill = Paint()..style = PaintingStyle.fill;

  void shape(Path path, Color color) {
    canvas.drawPath(path, _edge);
    canvas.drawPath(path, _fill..color = color);
    canvas.drawPath(path, _outline);
  }

  void oval(Rect rect, Color color, {bool border = true}) {
    final r = RRect.fromRectAndRadius(rect, Radius.circular(rect.shortestSide));
    if (border) canvas.drawRRect(r, _edge);
    canvas.drawRRect(r, _fill..color = color);
    if (border) canvas.drawRRect(r, _outline);
  }

  void circle(
    Offset center,
    double radius,
    Color color, {
    bool border = true,
  }) => oval(
    Rect.fromCircle(center: center, radius: radius),
    color,
    border: border,
  );

  void line(List<Offset> points, {Color color = _ink, double width = 2.8}) {
    final path = Path()..moveTo(points.first.dx, points.first.dy);
    for (final point in points.skip(1)) {
      path.lineTo(point.dx, point.dy);
    }
    canvas.drawPath(
      path,
      Paint()
        ..color = color
        ..style = PaintingStyle.stroke
        ..strokeWidth = width
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round,
    );
  }

  void dot(double x, double y, double radius, Color color) =>
      canvas.drawCircle(Offset(x, y), radius, _fill..color = color);

  void eye(double x, double y, {double width = 5, double height = 7}) {
    oval(
      Rect.fromCenter(center: Offset(x, y), width: width, height: height),
      _ink,
      border: false,
    );
    dot(x - 1, y - 2, 1.25, _white);
  }

  void smile(double x, double y, {double width = 17, bool frown = false}) {
    final path = Path()..moveTo(x - width / 2, y);
    if (frown) {
      path.quadraticBezierTo(x, y - 7, x + width / 2, y);
    } else {
      path.quadraticBezierTo(x, y + 9, x + width / 2, y);
    }
    canvas.drawPath(path, _outline);
  }

  Path _catBody() => Path()
    ..moveTo(20, 89)
    ..cubicTo(11, 78, 15, 57, 25, 48)
    ..lineTo(21, 18)
    ..cubicTo(20, 12, 24, 11, 29, 16)
    ..lineTo(42, 30)
    ..cubicTo(49, 27, 57, 27, 63, 30)
    ..lineTo(77, 15)
    ..cubicTo(82, 11, 85, 14, 83, 20)
    ..lineTo(78, 49)
    ..cubicTo(89, 61, 88, 80, 78, 89)
    ..cubicTo(62, 98, 36, 97, 20, 89)
    ..close();

  void cat({bool smug = false, bool crying = false}) {
    shape(_catBody(), const Color(0xffd8893f));
    oval(const Rect.fromLTWH(29, 57, 43, 31), const Color(0xffffe7bf));
    // Stripes and pink ears distinguish this as a tabby, not a generic face.
    shape(
      Path()
        ..moveTo(26, 22)
        ..lineTo(38, 33)
        ..lineTo(29, 36)
        ..close(),
      const Color(0xffefb0a0),
    );
    shape(
      Path()
        ..moveTo(76, 21)
        ..lineTo(65, 33)
        ..lineTo(74, 36)
        ..close(),
      const Color(0xffefb0a0),
    );
    for (final x in [37.0, 50.0, 63.0]) {
      line([Offset(x - 4, 33), Offset(x, 38), Offset(x + 3, 33)]);
    }
    if (crying) {
      oval(const Rect.fromLTWH(32, 44, 16, 17), _cream);
      oval(const Rect.fromLTWH(53, 44, 16, 17), _cream);
      eye(40, 51, width: 8, height: 11);
      eye(61, 51, width: 8, height: 11);
      shape(
        Path()
          ..moveTo(36, 59)
          ..cubicTo(33, 65, 35, 70, 39, 72)
          ..cubicTo(42, 68, 41, 64, 36, 59)
          ..close(),
        const Color(0xff61b9df),
      );
      shape(
        Path()
          ..moveTo(65, 59)
          ..cubicTo(62, 65, 64, 70, 68, 72)
          ..cubicTo(71, 68, 70, 64, 65, 59)
          ..close(),
        const Color(0xff61b9df),
      );
      smile(50, 71, width: 9, frown: true);
      circle(const Offset(50, 62), 2.3, _blush, border: false);
    } else {
      if (smug) {
        line([Offset(31, 49), Offset(45, 47)]);
        line([Offset(55, 47), Offset(69, 49)]);
        oval(const Rect.fromLTWH(34, 49, 16, 9), const Color(0xffc9d36a));
        oval(const Rect.fromLTWH(52, 49, 16, 9), const Color(0xffc9d36a));
        line([Offset(33, 49), Offset(50, 52), Offset(68, 49)]);
        dot(42, 53, 2, _ink);
        dot(59, 53, 2, _ink);
      } else {
        eye(41, 51);
        eye(60, 51);
      }
      shape(
        Path()
          ..moveTo(46, 62)
          ..quadraticBezierTo(50, 58, 54, 62)
          ..quadraticBezierTo(50, 67, 46, 62)
          ..close(),
        _blush,
      );
      smile(50, 66, width: 17, frown: crying);
      line([Offset(29, 63), Offset(39, 64)]);
      line([Offset(28, 68), Offset(38, 67)]);
      line([Offset(61, 64), Offset(72, 63)]);
      line([Offset(62, 67), Offset(73, 68)]);
    }
  }

  void hamster() {
    circle(const Offset(34, 27), 13, const Color(0xffc98463));
    circle(const Offset(67, 27), 13, const Color(0xffc98463));
    circle(const Offset(34, 27), 7, const Color(0xffefb2a1), border: false);
    circle(const Offset(67, 27), 7, const Color(0xffefb2a1), border: false);
    final body = Path()
      ..moveTo(19, 84)
      ..cubicTo(13, 68, 19, 48, 31, 41)
      ..cubicTo(37, 27, 63, 27, 69, 41)
      ..cubicTo(83, 49, 88, 70, 80, 84)
      ..cubicTo(65, 96, 34, 96, 19, 84)
      ..close();
    shape(body, const Color(0xffd99a62));
    oval(const Rect.fromLTWH(26, 50, 48, 39), const Color(0xffffead0));
    oval(const Rect.fromLTWH(34, 42, 13, 17), _cream);
    oval(const Rect.fromLTWH(54, 42, 13, 17), _cream);
    eye(41, 51, width: 7, height: 9);
    eye(60, 51, width: 7, height: 9);
    circle(const Offset(50, 64), 7, const Color(0xff6f302c));
    oval(const Rect.fromLTWH(47, 61, 6, 3), _blush, border: false);
    oval(const Rect.fromLTWH(31, 66, 11, 6), _blush, border: false);
    oval(const Rect.fromLTWH(58, 66, 11, 6), _blush, border: false);
    oval(const Rect.fromLTWH(33, 78, 12, 8), const Color(0xffedb585));
    oval(const Rect.fromLTWH(55, 78, 12, 8), const Color(0xffedb585));
  }

  void capybara() {
    oval(
      const Rect.fromLTWH(14, 37, 73, 52),
      const Color(0xff986341),
      border: true,
    );
    circle(const Offset(31, 40), 9, const Color(0xffa96e49));
    circle(const Offset(70, 41), 8, const Color(0xffa96e49));
    oval(const Rect.fromLTWH(21, 46, 57, 37), const Color(0xffbd875b));
    oval(const Rect.fromLTWH(20, 48, 31, 25), const Color(0xffc99168));
    oval(const Rect.fromLTWH(24, 57, 25, 18), const Color(0xffd7a579));
    eye(35, 47, width: 5, height: 3);
    oval(const Rect.fromLTWH(23, 56, 22, 14), const Color(0xffd8b28a));
    oval(const Rect.fromLTWH(29, 58, 8, 5), _ink, border: false);
    smile(38, 66, width: 12);
    // The citrus is a small accessory, not a background object.
    circle(const Offset(63, 25), 12, const Color(0xfff2a72f));
    for (final offset in [
      const Offset(58, 21),
      const Offset(67, 24),
      const Offset(61, 30),
    ]) {
      dot(offset.dx, offset.dy, 1, const Color(0xffffd36f));
    }
    line([Offset(62, 12), Offset(62, 6)]);
    shape(
      Path()
        ..moveTo(62, 10)
        ..quadraticBezierTo(71, 3, 76, 9)
        ..quadraticBezierTo(68, 14, 62, 10)
        ..close(),
      const Color(0xff62834a),
    );
  }

  void raccoon() {
    oval(const Rect.fromLTWH(18, 22, 64, 68), const Color(0xff77736f));
    circle(const Offset(31, 27), 12, const Color(0xff77736f));
    circle(const Offset(69, 27), 12, const Color(0xff77736f));
    circle(const Offset(31, 29), 6, const Color(0xffd69c88));
    circle(const Offset(69, 29), 6, const Color(0xffd69c88));
    shape(
      Path()
        ..moveTo(21, 48)
        ..quadraticBezierTo(34, 37, 49, 47)
        ..quadraticBezierTo(65, 36, 79, 48)
        ..lineTo(74, 61)
        ..quadraticBezierTo(62, 70, 50, 62)
        ..quadraticBezierTo(37, 70, 26, 61)
        ..close(),
      const Color(0xff373433),
    );
    eye(37, 53, width: 6, height: 8);
    eye(63, 53, width: 6, height: 8);
    oval(const Rect.fromLTWH(39, 61, 22, 15), const Color(0xffe7d8c3));
    circle(const Offset(50, 63), 4, _ink);
    smile(50, 69, width: 17);
    line(
      [Offset(34, 84), Offset(50, 77), Offset(66, 84)],
      color: _cream,
      width: 4,
    );
  }

  void shiba() {
    final body = Path()
      ..moveTo(18, 88)
      ..cubicTo(18, 77, 21, 66, 29, 60)
      ..lineTo(25, 17)
      ..cubicTo(25, 12, 29, 12, 33, 17)
      ..lineTo(45, 31)
      ..cubicTo(52, 28, 59, 28, 65, 31)
      ..lineTo(76, 17)
      ..cubicTo(81, 12, 85, 15, 82, 22)
      ..lineTo(77, 61)
      ..cubicTo(84, 68, 87, 80, 83, 89)
      ..cubicTo(62, 96, 37, 96, 18, 88)
      ..close();
    shape(body, const Color(0xffd9893f));
    shape(
      Path()
        ..moveTo(28, 65)
        ..quadraticBezierTo(50, 54, 73, 65)
        ..lineTo(77, 87)
        ..quadraticBezierTo(50, 96, 24, 86)
        ..close(),
      const Color(0xffffe7c5),
    );
    shape(
      Path()
        ..moveTo(30, 20)
        ..lineTo(42, 34)
        ..lineTo(33, 37)
        ..close(),
      const Color(0xffffd6b7),
    );
    shape(
      Path()
        ..moveTo(77, 21)
        ..lineTo(66, 34)
        ..lineTo(74, 38)
        ..close(),
      const Color(0xffffd6b7),
    );
    line([Offset(31, 49), Offset(44, 51)]);
    line([Offset(56, 51), Offset(69, 49)]);
    eye(39, 53, width: 8, height: 5);
    eye(61, 53, width: 8, height: 5);
    oval(const Rect.fromLTWH(44, 60, 13, 9), const Color(0xffffeed9));
    circle(const Offset(50, 59), 3.5, _ink);
    smile(50, 65, width: 16);
    oval(const Rect.fromLTWH(33, 78, 15, 8), const Color(0xffd9893f));
    oval(const Rect.fromLTWH(52, 78, 15, 8), const Color(0xffd9893f));
  }

  void sloth() {
    oval(const Rect.fromLTWH(20, 15, 60, 76), const Color(0xff987455));
    circle(const Offset(30, 26), 9, const Color(0xff987455));
    circle(const Offset(70, 26), 9, const Color(0xff987455));
    oval(const Rect.fromLTWH(29, 32, 42, 43), const Color(0xffe9d2aa));
    shape(
      Path()
        ..moveTo(35, 37)
        ..quadraticBezierTo(50, 28, 64, 38)
        ..lineTo(57, 51)
        ..quadraticBezierTo(48, 58, 39, 51)
        ..close(),
      const Color(0xff6f533f),
    );
    eye(43, 44, width: 6, height: 7);
    eye(57, 44, width: 6, height: 7);
    oval(const Rect.fromLTWH(46, 53, 9, 7), _ink);
    smile(50, 65, width: 15);
    oval(const Rect.fromLTWH(20, 65, 24, 17), const Color(0xff987455));
    oval(const Rect.fromLTWH(56, 65, 24, 17), const Color(0xff987455));
    // A clear two-finger peace sign on the raised paw.
    line([Offset(27, 70), Offset(21, 53), Offset(17, 36)], width: 5);
    line([Offset(26, 70), Offset(28, 52), Offset(31, 35)], width: 5);
    circle(const Offset(27, 72), 7, const Color(0xff987455));
  }

  void bunny() {
    oval(const Rect.fromLTWH(20, 40, 60, 52), const Color(0xffd7bda0));
    shape(
      Path()
        ..moveTo(34, 48)
        ..cubicTo(18, 31, 12, 4, 23, 6)
        ..cubicTo(36, 8, 42, 29, 47, 43)
        ..close(),
      const Color(0xffead7bf),
    );
    shape(
      Path()
        ..moveTo(53, 43)
        ..cubicTo(60, 23, 68, 6, 78, 9)
        ..cubicTo(89, 15, 75, 41, 65, 52)
        ..close(),
      const Color(0xffead7bf),
    );
    line(
      [Offset(30, 39), Offset(26, 16), Offset(31, 27)],
      color: _blush,
      width: 3,
    );
    line(
      [Offset(66, 42), Offset(77, 19), Offset(68, 29)],
      color: _blush,
      width: 3,
    );
    line([Offset(34, 58), Offset(46, 61)]);
    line([Offset(55, 61), Offset(67, 58)]);
    eye(41, 62, width: 7, height: 5);
    eye(60, 62, width: 7, height: 5);
    oval(const Rect.fromLTWH(46, 68, 9, 6), _blush, border: false);
    line([Offset(49, 72), Offset(47, 78), Offset(43, 78)]);
    line([Offset(51, 72), Offset(54, 78), Offset(58, 78)]);
    oval(const Rect.fromLTWH(29, 78, 43, 13), const Color(0xffd7bda0));
    line([Offset(34, 80), Offset(65, 80)], width: 5);
  }

  void duck() {
    oval(const Rect.fromLTWH(17, 31, 69, 57), _cream);
    circle(const Offset(43, 34), 23, _cream);
    oval(const Rect.fromLTWH(25, 18, 39, 13), const Color(0xfffffdf7));
    // Sunglasses frame and lenses.
    oval(const Rect.fromLTWH(22, 23, 25, 17), const Color(0xff252b31));
    oval(const Rect.fromLTWH(49, 23, 25, 17), const Color(0xff252b31));
    line([Offset(46, 30), Offset(50, 30)], color: _ink, width: 4);
    line(
      [Offset(23, 24), Offset(73, 24)],
      color: const Color(0xff916538),
      width: 3,
    );
    line(
      [Offset(30, 25), Offset(39, 36)],
      color: const Color(0xff95a8b3),
      width: 2,
    );
    line(
      [Offset(57, 25), Offset(66, 36)],
      color: const Color(0xff95a8b3),
      width: 2,
    );
    shape(
      Path()
        ..moveTo(39, 47)
        ..quadraticBezierTo(50, 39, 62, 47)
        ..lineTo(51, 57)
        ..close(),
      const Color(0xffe99a38),
    );
    oval(const Rect.fromLTWH(42, 68, 28, 12), _cream);
    line([Offset(23, 56), Offset(44, 62), Offset(38, 69)], width: 5);
    line([Offset(78, 56), Offset(59, 62), Offset(65, 69)], width: 5);
  }

  void opossum() {
    oval(const Rect.fromLTWH(17, 24, 66, 67), const Color(0xff777477));
    circle(const Offset(30, 29), 12, const Color(0xff777477));
    circle(const Offset(70, 29), 12, const Color(0xff777477));
    circle(const Offset(30, 30), 6, const Color(0xffd99c9b));
    circle(const Offset(70, 30), 6, const Color(0xffd99c9b));
    oval(const Rect.fromLTWH(28, 36, 44, 36), const Color(0xfff0e5dc));
    circle(const Offset(40, 51), 10, _cream);
    circle(const Offset(61, 51), 10, _cream);
    eye(41, 51, width: 8, height: 10);
    eye(61, 51, width: 8, height: 10);
    oval(const Rect.fromLTWH(43, 65, 17, 19), const Color(0xff6a3538));
    oval(const Rect.fromLTWH(47, 66, 9, 4), _cream, border: false);
    oval(const Rect.fromLTWH(45, 78, 11, 9), _blush, border: false);
    line([Offset(26, 81), Offset(14, 73), Offset(10, 64)], width: 5);
    line([Offset(74, 81), Offset(86, 72), Offset(91, 62)], width: 5);
  }

  void otter() {
    oval(const Rect.fromLTWH(20, 27, 61, 64), const Color(0xff986344));
    circle(const Offset(31, 31), 9, const Color(0xff986344));
    circle(const Offset(70, 31), 9, const Color(0xff986344));
    oval(const Rect.fromLTWH(29, 44, 45, 42), const Color(0xffe7c59c));
    eye(41, 49, width: 6, height: 7);
    eye(59, 49, width: 6, height: 7);
    oval(const Rect.fromLTWH(44, 57, 13, 9), _ink);
    smile(50, 66, width: 17);
    circle(const Offset(35, 63), 3, _blush, border: false);
    circle(const Offset(66, 63), 3, _blush, border: false);
    oval(const Rect.fromLTWH(17, 66, 30, 18), const Color(0xff986344));
    circle(const Offset(39, 65), 10, const Color(0xff986344));
    line(
      [Offset(37, 70), Offset(44, 66)],
      color: const Color(0xffd3aa7b),
      width: 2,
    );
  }

  void fox() {
    final head = Path()
      ..moveTo(19, 51)
      ..lineTo(22, 16)
      ..cubicTo(23, 10, 27, 12, 31, 16)
      ..lineTo(43, 30)
      ..cubicTo(50, 27, 57, 28, 63, 31)
      ..lineTo(76, 15)
      ..cubicTo(80, 11, 84, 13, 83, 20)
      ..lineTo(79, 55)
      ..cubicTo(76, 79, 60, 91, 42, 84)
      ..cubicTo(26, 79, 18, 67, 19, 51)
      ..close();
    shape(head, const Color(0xffdf7836));
    shape(
      Path()
        ..moveTo(30, 62)
        ..quadraticBezierTo(50, 50, 71, 62)
        ..quadraticBezierTo(63, 81, 50, 81)
        ..quadraticBezierTo(37, 81, 30, 62)
        ..close(),
      _cream,
    );
    shape(
      Path()
        ..moveTo(30, 18)
        ..lineTo(41, 34)
        ..lineTo(32, 36)
        ..close(),
      const Color(0xfff2bd9c),
    );
    shape(
      Path()
        ..moveTo(76, 18)
        ..lineTo(65, 34)
        ..lineTo(74, 38)
        ..close(),
      const Color(0xfff2bd9c),
    );
    line([Offset(32, 51), Offset(46, 55)]);
    eye(39, 53, width: 7, height: 5);
    eye(62, 53, width: 7, height: 5);
    // One paw covers the brow in a recognizable facepalm.
    oval(const Rect.fromLTWH(38, 42, 28, 16), const Color(0xffe98c4b));
    line(
      [Offset(44, 44), Offset(43, 54)],
      color: const Color(0xffffd3aa),
      width: 2,
    );
    line(
      [Offset(51, 43), Offset(50, 54)],
      color: const Color(0xffffd3aa),
      width: 2,
    );
    line(
      [Offset(58, 44), Offset(57, 54)],
      color: const Color(0xffffd3aa),
      width: 2,
    );
    circle(const Offset(50, 68), 4, _ink);
  }

  void frog() {
    oval(const Rect.fromLTWH(13, 38, 74, 51), const Color(0xff78a846));
    circle(const Offset(32, 38), 16, const Color(0xff8cbd50));
    circle(const Offset(69, 38), 16, const Color(0xff8cbd50));
    oval(const Rect.fromLTWH(23, 43, 54, 41), const Color(0xff93c956));
    circle(const Offset(32, 36), 9, const Color(0xffffd956));
    circle(const Offset(69, 36), 9, const Color(0xffffd956));
    oval(const Rect.fromLTWH(28, 34, 9, 8), _ink);
    oval(const Rect.fromLTWH(65, 34, 9, 8), _ink);
    circle(const Offset(30, 32), 1.8, _white, border: false);
    circle(const Offset(67, 32), 1.8, _white, border: false);
    oval(const Rect.fromLTWH(36, 54, 30, 16), const Color(0xffb3d96f));
    line([Offset(41, 60), Offset(48, 62), Offset(57, 60)], width: 2);
    oval(const Rect.fromLTWH(27, 68, 26, 14), const Color(0xff78a846));
    oval(const Rect.fromLTWH(49, 68, 26, 14), const Color(0xff78a846));
  }

  void redPanda() {
    final body = Path()
      ..moveTo(18, 88)
      ..cubicTo(13, 72, 19, 55, 29, 47)
      ..lineTo(25, 18)
      ..cubicTo(25, 13, 29, 12, 33, 17)
      ..lineTo(44, 30)
      ..cubicTo(51, 27, 58, 28, 64, 31)
      ..lineTo(76, 17)
      ..cubicTo(80, 13, 84, 15, 82, 21)
      ..lineTo(77, 50)
      ..cubicTo(86, 61, 87, 79, 79, 89)
      ..cubicTo(60, 96, 37, 96, 18, 88)
      ..close();
    shape(body, const Color(0xffbd603b));
    oval(const Rect.fromLTWH(29, 39, 43, 42), const Color(0xffffe7ca));
    shape(
      Path()
        ..moveTo(29, 19)
        ..lineTo(42, 33)
        ..lineTo(32, 38)
        ..close(),
      const Color(0xff433531),
    );
    shape(
      Path()
        ..moveTo(77, 19)
        ..lineTo(65, 33)
        ..lineTo(74, 38)
        ..close(),
      const Color(0xff433531),
    );
    oval(const Rect.fromLTWH(33, 43, 18, 18), const Color(0xff563a32));
    oval(const Rect.fromLTWH(51, 43, 18, 18), const Color(0xff563a32));
    eye(42, 51, width: 8, height: 9);
    eye(60, 51, width: 8, height: 9);
    oval(const Rect.fromLTWH(43, 62, 15, 9), _ink);
    circle(const Offset(50, 61), 4, _ink);
    oval(const Rect.fromLTWH(34, 78, 15, 8), const Color(0xffbd603b));
    oval(const Rect.fromLTWH(52, 78, 15, 8), const Color(0xffbd603b));
    line(
      [Offset(76, 76), Offset(88, 82), Offset(92, 74)],
      color: const Color(0xffbd603b),
      width: 6,
    );
  }

  void bear() {
    oval(const Rect.fromLTWH(13, 40, 77, 48), const Color(0xff956a48));
    circle(const Offset(31, 43), 13, const Color(0xff956a48));
    circle(const Offset(73, 43), 13, const Color(0xff956a48));
    circle(const Offset(31, 43), 6, const Color(0xffc59770));
    circle(const Offset(73, 43), 6, const Color(0xffc59770));
    oval(const Rect.fromLTWH(19, 48, 58, 33), const Color(0xffb88963));
    oval(const Rect.fromLTWH(55, 52, 15, 8), const Color(0xfff1dfc5));
    eye(40, 57, width: 6, height: 3);
    eye(60, 57, width: 6, height: 3);
    oval(const Rect.fromLTWH(43, 63, 15, 10), const Color(0xffd9b792));
    circle(const Offset(50, 64), 3, _ink);
    smile(50, 69, width: 11);
    oval(const Rect.fromLTWH(18, 76, 30, 14), const Color(0xff956a48));
    oval(const Rect.fromLTWH(58, 75, 28, 15), const Color(0xff956a48));
    oval(const Rect.fromLTWH(14, 68, 20, 17), const Color(0xff956a48));
    oval(const Rect.fromLTWH(70, 68, 20, 17), const Color(0xff956a48));
  }
}
