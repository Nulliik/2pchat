import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/painting.dart';

/// A sticker that is drawn, not stored: an emoji on a colored tile.
typedef BuiltinSticker = ({String pack, String id, String emoji, int color});

const builtinPackTitles = {'moods': '2P Moods', 'animals': '2P Animals'};

/// The packs of the Kotlin client, with the same names.
const builtinStickers = <BuiltinSticker>[
  (pack: 'moods', id: 'love', emoji: '❤️', color: 0xFFFFD9E2),
  (pack: 'moods', id: 'laugh', emoji: '😂', color: 0xFFFFE8A3),
  (pack: 'moods', id: 'cool', emoji: '😎', color: 0xFFCFE8FF),
  (pack: 'moods', id: 'party', emoji: '🥳', color: 0xFFE4D5FF),
  (pack: 'moods', id: 'fire', emoji: '🔥', color: 0xFFFFD2B8),
  (pack: 'moods', id: 'hello', emoji: '👋', color: 0xFFD9F3DF),
  (pack: 'moods', id: 'wow', emoji: '🤯', color: 0xFFFFE0B2),
  (pack: 'moods', id: 'thanks', emoji: '🙏', color: 0xFFDCE5FF),
  (pack: 'moods', id: 'thumbsup', emoji: '👍', color: 0xFFC8E6C9),
  (pack: 'moods', id: 'thumbsdown', emoji: '👎', color: 0xFFFFCDD2),
  (pack: 'moods', id: 'sob', emoji: '😭', color: 0xFFBBDEFB),
  (pack: 'moods', id: 'scream', emoji: '😱', color: 0xFFE1BEE7),
  (pack: 'moods', id: 'poo', emoji: '💩', color: 0xFFD7CCC8),
  (pack: 'moods', id: 'clown', emoji: '🤡', color: 0xFFFFF9C4),
  (pack: 'moods', id: 'hundred', emoji: '💯', color: 0xFFFFCCBC),
  (pack: 'moods', id: 'tada', emoji: '🎉', color: 0xFFF8BBD0),
  (pack: 'moods', id: 'loved', emoji: '🥰', color: 0xFFFFCDD2),
  (pack: 'moods', id: 'devil', emoji: '😈', color: 0xFFE1BEE7),
  (pack: 'moods', id: 'sleepy', emoji: '😴', color: 0xFFC5CAE9),
  (pack: 'moods', id: 'thinking', emoji: '🤔', color: 0xFFFFF59D),
  (pack: 'moods', id: 'point_laugh', emoji: '🫵😂', color: 0xFFFFE8A3),
  (pack: 'moods', id: 'pointing', emoji: '🫵', color: 0xFFFFE082),
  (pack: 'moods', id: 'stare', emoji: '😳', color: 0xFFFFE0B2),
  (pack: 'moods', id: 'sus', emoji: '🤨', color: 0xFFFFF59D),
  (pack: 'moods', id: 'monocle', emoji: '🧐', color: 0xFFE0F2F1),
  (pack: 'moods', id: 'melting', emoji: '🫠', color: 0xFFFFD54F),
  (pack: 'moods', id: 'skull', emoji: '💀', color: 0xFFECEFF1),
  (pack: 'moods', id: 'shh', emoji: '🤫', color: 0xFFB2DFDB),
  (pack: 'moods', id: 'salute', emoji: '🫡', color: 0xFFDCEDC8),
  (pack: 'moods', id: 'rocket', emoji: '🚀', color: 0xFFB3E5FC),
  (pack: 'moods', id: 'star', emoji: '⭐', color: 0xFFFFF176),
  (pack: 'animals', id: 'fox', emoji: '🦊', color: 0xFFFFE0B2),
  (pack: 'animals', id: 'cat', emoji: '🐱', color: 0xFFFFF9C4),
  (pack: 'animals', id: 'dog', emoji: '🐶', color: 0xFFFFECB3),
  (pack: 'animals', id: 'panda', emoji: '🐼', color: 0xFFE0E0E0),
  (pack: 'animals', id: 'lion', emoji: '🦁', color: 0xFFFFE082),
  (pack: 'animals', id: 'tiger', emoji: '🐯', color: 0xFFFFCC80),
  (pack: 'animals', id: 'frog', emoji: '🐸', color: 0xFFC8E6C9),
  (pack: 'animals', id: 'unicorn', emoji: '🦄', color: 0xFFF8BBD0),
  (pack: 'animals', id: 'monkey', emoji: '🐵', color: 0xFFD7CCC8),
  (pack: 'animals', id: 'bunny', emoji: '🐰', color: 0xFFF5F5F5),
  (pack: 'animals', id: 'owl', emoji: '🦉', color: 0xFFD7CCC8),
  (pack: 'animals', id: 'penguin', emoji: '🐧', color: 0xFFCFD8DC),
];

/// Paints [sticker] into a square of [side].
void paintBuiltinSticker(ui.Canvas canvas, double side, BuiltinSticker sticker) {
  final tile = RRect.fromRectAndRadius(
    Rect.fromLTRB(side * .07, side * .07, side * .93, side * .93),
    Radius.circular(side / 4),
  );
  canvas.drawRRect(tile, Paint()..color = Color(sticker.color));
  var size = side / 2;
  var text = _emoji(sticker.emoji, size);
  if (text.width > side * .7) {
    size *= side * .7 / text.width;
    text.dispose();
    text = _emoji(sticker.emoji, size);
  }
  text.paint(
    canvas,
    Offset((side - text.width) / 2, (side - text.height) / 2),
  );
  text.dispose();
}

TextPainter _emoji(String emoji, double size) => TextPainter(
  text: TextSpan(
    text: emoji,
    style: TextStyle(fontSize: size, color: const Color(0xFF000000)),
  ),
  textDirection: TextDirection.ltr,
)..layout();

/// A PNG of [sticker].
Future<Uint8List> drawBuiltinSticker(
  BuiltinSticker sticker, {
  int side = 512,
}) async {
  final recorder = ui.PictureRecorder();
  paintBuiltinSticker(ui.Canvas(recorder), side.toDouble(), sticker);
  final picture = recorder.endRecording();
  final image = await picture.toImage(side, side);
  picture.dispose();
  try {
    final png = await image.toByteData(format: ui.ImageByteFormat.png);
    return png!.buffer.asUint8List();
  } finally {
    image.dispose();
  }
}
