import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:twopchat_preview/stickers/builtin_stickers.dart';

void main() {
  test('Funny animals replaces the built-in animal emoji pack', () {
    final animals = builtinStickers
        .where((sticker) => sticker.pack == 'funny_animals')
        .toList();

    expect(builtinPackTitles['funny_animals'], 'funny animals');
    expect(builtinPackTitles.containsKey('animals'), isFalse);
    expect(animals, hasLength(15));
    expect(animals.every((sticker) => sticker.illustrated), isTrue);
    expect(animals.every((sticker) => sticker.emoji.isNotEmpty), isTrue);
    expect(animals.map((sticker) => sticker.id).toSet(), hasLength(15));
  });

  test(
    'each illustrated sticker renders as a separate transparent PNG',
    () async {
      for (final sticker in builtinStickers.where((item) => item.illustrated)) {
        final png = await drawBuiltinSticker(sticker, side: 128);
        final codec = await ui.instantiateImageCodec(png);
        final image = (await codec.getNextFrame()).image;
        final bytes = (await image.toByteData(
          format: ui.ImageByteFormat.rawRgba,
        ))!;
        int alphaAt(int x, int y) =>
            bytes.getUint8((y * image.width + x) * 4 + 3);
        var visiblePixels = 0;
        for (var y = 0; y < image.height; y++) {
          for (var x = 0; x < image.width; x++) {
            if (alphaAt(x, y) > 0) visiblePixels++;
          }
        }

        expect(png, isA<Uint8List>());
        expect((image.width, image.height), (128, 128));
        expect(
          visiblePixels,
          greaterThan(0),
          reason: '${sticker.id} must be drawn',
        );
        for (final corner in const [(0, 0), (127, 0), (0, 127), (127, 127)]) {
          expect(
            alphaAt(corner.$1, corner.$2),
            0,
            reason: '${sticker.id} must have a transparent background',
          );
        }
        expect(
          sticker.emoji,
          isNotEmpty,
          reason: '${sticker.id} needs an associated emoji',
        );
        image.dispose();
        codec.dispose();
      }
    },
  );
}
