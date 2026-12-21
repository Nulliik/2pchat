import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/painting.dart';

import 'funny_animals.dart';

/// A sticker that is drawn, not stored: an emoji on a colored tile or a
/// transparent illustration.
typedef BuiltinSticker = ({
  String pack,
  String id,
  String emoji,
  int color,
  bool illustrated,
});

const builtinPackTitles = {
  'moods': '2P Moods',
  'funny_animals': 'funny animals',
};

/// Emoji stickers and the illustrated animal pack bundled with the app.
const builtinStickers = <BuiltinSticker>[
  (
    pack: 'moods',
    id: 'love',
    emoji: '❤️',
    color: 0xFFFFD9E2,
    illustrated: false,
  ),
  (
    pack: 'moods',
    id: 'laugh',
    emoji: '😂',
    color: 0xFFFFE8A3,
    illustrated: false,
  ),
  (
    pack: 'moods',
    id: 'cool',
    emoji: '😎',
    color: 0xFFCFE8FF,
    illustrated: false,
  ),
  (
    pack: 'moods',
    id: 'party',
    emoji: '🥳',
    color: 0xFFE4D5FF,
    illustrated: false,
  ),
  (
    pack: 'moods',
    id: 'fire',
    emoji: '🔥',
    color: 0xFFFFD2B8,
    illustrated: false,
  ),
  (
    pack: 'moods',
    id: 'hello',
    emoji: '👋',
    color: 0xFFD9F3DF,
    illustrated: false,
  ),
  (
    pack: 'moods',
    id: 'wow',
    emoji: '🤯',
    color: 0xFFFFE0B2,
    illustrated: false,
  ),
  (
    pack: 'moods',
    id: 'thanks',
    emoji: '🙏',
    color: 0xFFDCE5FF,
    illustrated: false,
  ),
  (
    pack: 'moods',
    id: 'thumbsup',
    emoji: '👍',
    color: 0xFFC8E6C9,
    illustrated: false,
  ),
  (
    pack: 'moods',
    id: 'thumbsdown',
    emoji: '👎',
    color: 0xFFFFCDD2,
    illustrated: false,
  ),
  (
    pack: 'moods',
    id: 'sob',
    emoji: '😭',
    color: 0xFFBBDEFB,
    illustrated: false,
  ),
  (
    pack: 'moods',
    id: 'scream',
    emoji: '😱',
    color: 0xFFE1BEE7,
    illustrated: false,
  ),
  (
    pack: 'moods',
    id: 'poo',
    emoji: '💩',
    color: 0xFFD7CCC8,
    illustrated: false,
  ),
  (
    pack: 'moods',
    id: 'clown',
    emoji: '🤡',
    color: 0xFFFFF9C4,
    illustrated: false,
  ),
  (
    pack: 'moods',
    id: 'hundred',
    emoji: '💯',
    color: 0xFFFFCCBC,
    illustrated: false,
  ),
  (
    pack: 'moods',
    id: 'tada',
    emoji: '🎉',
    color: 0xFFF8BBD0,
    illustrated: false,
  ),
  (
    pack: 'moods',
    id: 'loved',
    emoji: '🥰',
    color: 0xFFFFCDD2,
    illustrated: false,
  ),
  (
    pack: 'moods',
    id: 'devil',
    emoji: '😈',
    color: 0xFFE1BEE7,
    illustrated: false,
  ),
  (
    pack: 'moods',
    id: 'sleepy',
    emoji: '😴',
    color: 0xFFC5CAE9,
    illustrated: false,
  ),
  (
    pack: 'moods',
    id: 'thinking',
    emoji: '🤔',
    color: 0xFFFFF59D,
    illustrated: false,
  ),
  (
    pack: 'moods',
    id: 'point_laugh',
    emoji: '🫵😂',
    color: 0xFFFFE8A3,
    illustrated: false,
  ),
  (
    pack: 'moods',
    id: 'pointing',
    emoji: '🫵',
    color: 0xFFFFE082,
    illustrated: false,
  ),
  (
    pack: 'moods',
    id: 'stare',
    emoji: '😳',
    color: 0xFFFFE0B2,
    illustrated: false,
  ),
  (
    pack: 'moods',
    id: 'sus',
    emoji: '🤨',
    color: 0xFFFFF59D,
    illustrated: false,
  ),
  (
    pack: 'moods',
    id: 'monocle',
    emoji: '🧐',
    color: 0xFFE0F2F1,
    illustrated: false,
  ),
  (
    pack: 'moods',
    id: 'melting',
    emoji: '🫠',
    color: 0xFFFFD54F,
    illustrated: false,
  ),
  (
    pack: 'moods',
    id: 'skull',
    emoji: '💀',
    color: 0xFFECEFF1,
    illustrated: false,
  ),
  (
    pack: 'moods',
    id: 'shh',
    emoji: '🤫',
    color: 0xFFB2DFDB,
    illustrated: false,
  ),
  (
    pack: 'moods',
    id: 'salute',
    emoji: '🫡',
    color: 0xFFDCEDC8,
    illustrated: false,
  ),
  (
    pack: 'moods',
    id: 'rocket',
    emoji: '🚀',
    color: 0xFFB3E5FC,
    illustrated: false,
  ),
  (
    pack: 'moods',
    id: 'star',
    emoji: '⭐',
    color: 0xFFFFF176,
    illustrated: false,
  ),
  (
    pack: 'funny_animals',
    id: 'smug_cat',
    emoji: '😏',
    color: 0,
    illustrated: true,
  ),
  (
    pack: 'funny_animals',
    id: 'startled_hamster',
    emoji: '😱',
    color: 0,
    illustrated: true,
  ),
  (
    pack: 'funny_animals',
    id: 'orange_capybara',
    emoji: '😌',
    color: 0,
    illustrated: true,
  ),
  (
    pack: 'funny_animals',
    id: 'scheming_raccoon',
    emoji: '😈',
    color: 0,
    illustrated: true,
  ),
  (
    pack: 'funny_animals',
    id: 'smug_shiba',
    emoji: '😏',
    color: 0,
    illustrated: true,
  ),
  (
    pack: 'funny_animals',
    id: 'peace_sloth',
    emoji: '✌️',
    color: 0,
    illustrated: true,
  ),
  (
    pack: 'funny_animals',
    id: 'crying_cat',
    emoji: '😭',
    color: 0,
    illustrated: true,
  ),
  (
    pack: 'funny_animals',
    id: 'grumpy_bunny',
    emoji: '😠',
    color: 0,
    illustrated: true,
  ),
  (
    pack: 'funny_animals',
    id: 'cool_duck',
    emoji: '😎',
    color: 0,
    illustrated: true,
  ),
  (
    pack: 'funny_animals',
    id: 'silly_opossum',
    emoji: '😜',
    color: 0,
    illustrated: true,
  ),
  (
    pack: 'funny_animals',
    id: 'bashful_otter',
    emoji: '🥰',
    color: 0,
    illustrated: true,
  ),
  (
    pack: 'funny_animals',
    id: 'facepalm_fox',
    emoji: '🤦',
    color: 0,
    illustrated: true,
  ),
  (
    pack: 'funny_animals',
    id: 'sleepy_frog',
    emoji: '😴',
    color: 0,
    illustrated: true,
  ),
  (
    pack: 'funny_animals',
    id: 'surprised_red_panda',
    emoji: '😮',
    color: 0,
    illustrated: true,
  ),
  (
    pack: 'funny_animals',
    id: 'sleepy_bear',
    emoji: '🥱',
    color: 0,
    illustrated: true,
  ),
];

/// Paints [sticker] into a square of [side].
void paintBuiltinSticker(
  ui.Canvas canvas,
  double side,
  BuiltinSticker sticker,
) {
  if (sticker.illustrated) {
    paintFunnyAnimal(canvas, side, sticker.id);
    return;
  }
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
  text.paint(canvas, Offset((side - text.width) / 2, (side - text.height) / 2));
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
