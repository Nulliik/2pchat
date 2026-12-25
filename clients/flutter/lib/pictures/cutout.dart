import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/painting.dart';

/// The pixels of a picture whose background is being removed. Colors are
/// premultiplied, so an erased pixel is zero in every channel.
class Cutout {
  Cutout._(this.width, this.height, this._original)
    : pixels = Uint8List.fromList(_original);

  static Future<Cutout> of(ui.Image image) async {
    final data = await image.toByteData();
    return Cutout._(image.width, image.height, data!.buffer.asUint8List());
  }

  final int width;
  final int height;
  final Uint8List _original;

  /// RGBA, changed in place.
  final Uint8List pixels;

  static const _steps = 12;
  final _undo = <Uint8List>[];

  bool get canUndo => _undo.isNotEmpty;

  /// Remembers the state before a change.
  void checkpoint() {
    if (_undo.length == _steps) _undo.removeAt(0);
    _undo.add(Uint8List.fromList(pixels));
  }

  void undo() {
    if (_undo.isNotEmpty) pixels.setAll(0, _undo.removeLast());
  }

  void reset() {
    checkpoint();
    pixels.setAll(0, _original);
  }

  /// Erases the area of similar color around a point.
  void eraseAt(int x, int y, double tolerance) {
    if (x < 0 || y < 0 || x >= width || y >= height) return;
    final start = y * width + x;
    if (pixels[start * 4 + 3] < 15) return;
    _flood(start, Uint8List(width * height), tolerance * 1.6);
  }

  /// Erases what touches the corners, the top and the upper sides.
  void eraseBackground(double tolerance) {
    final seen = Uint8List(width * height);
    final seeds = <int>[
      0,
      width - 1,
      (height - 1) * width,
      height * width - 1,
      for (var x = 0; x < width; x += 12) x,
      for (var y = 0; y < height ~/ 2; y += 12) ...[
        y * width,
        y * width + width - 1,
      ],
    ];
    for (final seed in seeds) {
      if (seen[seed] == 0 && pixels[seed * 4 + 3] >= 20) {
        _flood(seed, seen, tolerance * 1.5);
      }
    }
  }

  void _flood(int start, Uint8List seen, double tolerance) {
    final red = pixels[start * 4];
    final green = pixels[start * 4 + 1];
    final blue = pixels[start * 4 + 2];
    bool similar(int i) {
      if (pixels[i * 4 + 3] < 20) return true;
      final r = red - pixels[i * 4];
      final g = green - pixels[i * 4 + 1];
      final b = blue - pixels[i * 4 + 2];
      final mean = (red + pixels[i * 4]) / 2;
      // Weighted like the eye sees it.
      return (2 + mean / 256) * r * r +
              4 * g * g +
              (2 + (255 - mean) / 256) * b * b <=
          tolerance * tolerance;
    }

    final queue = Int32List(width * height);
    var tail = 0;
    queue[tail++] = start;
    seen[start] = 1;
    for (var head = 0; head < tail; head++) {
      final i = queue[head];
      final x = i % width;
      void visit(int next) {
        if (seen[next] != 0 || !similar(next)) return;
        seen[next] = 1;
        queue[tail++] = next;
      }

      if (x > 0) visit(i - 1);
      if (x < width - 1) visit(i + 1);
      if (i >= width) visit(i - width);
      if (i < (height - 1) * width) visit(i + width);
      pixels.fillRange(i * 4, i * 4 + 4, 0);
    }
  }

  /// Erases, or brings back, a round spot.
  void brush(double x, double y, double radius, {required bool restore}) {
    final left = math.max(0, (x - radius).floor());
    final right = math.min(width - 1, (x + radius).ceil());
    final bottom = math.min(height - 1, (y + radius).ceil());
    for (var row = math.max(0, (y - radius).floor()); row <= bottom; row++) {
      for (var column = left; column <= right; column++) {
        final dx = column + .5 - x;
        final dy = row + .5 - y;
        if (dx * dx + dy * dy > radius * radius) continue;
        final i = (row * width + column) * 4;
        for (var channel = i; channel < i + 4; channel++) {
          pixels[channel] = restore ? _original[channel] : 0;
        }
      }
    }
  }

  /// Keeps only what is inside the outline.
  void keepInside(List<Offset> outline) {
    if (outline.length < 3) return;
    for (var y = 0; y < height; y++) {
      // Where the middle of the row crosses the outline.
      final middle = y + .5;
      final crossings = <double>[];
      for (var i = 0; i < outline.length; i++) {
        final a = outline[i];
        final b = outline[(i + 1) % outline.length];
        if ((a.dy <= middle) != (b.dy <= middle)) {
          crossings.add(a.dx + (middle - a.dy) / (b.dy - a.dy) * (b.dx - a.dx));
        }
      }
      crossings.sort();
      var next = 0;
      for (var x = 0; x < width; x++) {
        while (next < crossings.length && crossings[next] <= x + .5) {
          next++;
        }
        if (next.isEven) {
          final i = (y * width + x) * 4;
          pixels.fillRange(i, i + 4, 0);
        }
      }
    }
  }

  Future<ui.Image> image() async {
    final buffer = await ui.ImmutableBuffer.fromUint8List(pixels);
    final descriptor = ui.ImageDescriptor.raw(
      buffer,
      width: width,
      height: height,
      pixelFormat: ui.PixelFormat.rgba8888,
    );
    final codec = await descriptor.instantiateCodec();
    try {
      return (await codec.getNextFrame()).image;
    } finally {
      codec.dispose();
      descriptor.dispose();
      buffer.dispose();
    }
  }

  /// The result as PNG, its longer side at most [side].
  Future<Uint8List> render(int side, {required bool outline}) async {
    final source = await image();
    final scale = math.min(1.0, side / math.max(width, height));
    final size = Size(
      math.max(1, width * scale).roundToDouble(),
      math.max(1, height * scale).roundToDouble(),
    );
    final recorder = ui.PictureRecorder();
    paintCutout(
      ui.Canvas(recorder),
      source,
      Offset.zero & size,
      outline: outline,
    );
    final picture = recorder.endRecording();
    final result = await picture.toImage(size.width.toInt(), size.height.toInt());
    picture.dispose();
    source.dispose();
    try {
      final png = await result.toByteData(format: ui.ImageByteFormat.png);
      return png!.buffer.asUint8List();
    } finally {
      result.dispose();
    }
  }
}

/// Paints a cut out picture, with a white edge around it if [outline] is set.
void paintCutout(
  ui.Canvas canvas,
  ui.Image image,
  Rect into, {
  required bool outline,
}) {
  final source = Rect.fromLTWH(
    0,
    0,
    image.width.toDouble(),
    image.height.toDouble(),
  );
  if (!outline) {
    canvas.drawImageRect(
      image,
      source,
      into,
      Paint()..filterQuality = FilterQuality.medium,
    );
    return;
  }
  // The edge needs room within the same size.
  final width = into.longestSide * .027;
  final inner = into.deflate(width * 1.6);
  final white = Paint()
    ..filterQuality = FilterQuality.medium
    ..colorFilter = const ColorFilter.mode(Color(0xFFFFFFFF), BlendMode.srcIn);
  for (var i = 0; i < 24; i++) {
    final angle = 2 * math.pi * i / 24;
    canvas.drawImageRect(
      image,
      source,
      inner.shift(Offset(math.cos(angle), math.sin(angle)) * width),
      white,
    );
  }
  canvas.drawImageRect(
    image,
    source,
    inner,
    Paint()..filterQuality = FilterQuality.medium,
  );
}
