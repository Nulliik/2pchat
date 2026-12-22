import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/widgets.dart';
import 'package:twopchat_preview/stickers/builtin_stickers.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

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
    expect(animals.map((sticker) => sticker.emoji).toSet(), hasLength(15));
  });

  test('only built-in mood stickers are identified for chat motion', () {
    expect(
      builtinEmojiStickerForFile('2psticker_moods--love.webp')?.id,
      'love',
    );
    expect(
      builtinEmojiStickerForFile('2psticker_funny_animals--smug_cat.webp'),
      isNull,
    );
    expect(builtinEmojiStickerForFile('2psticker_moods--unknown.webp'), isNull);
    expect(builtinEmojiStickerForFile('sticker.webp'), isNull);
  });

  test('sticker entrance stays pending until its animation starts', () {
    final tracker = StickerEntranceTracker();
    tracker.queue('outgoing-id');

    // Image loading and ordinary chat rebuilds may ask more than once.
    expect(tracker.shouldPlay('outgoing-id', recent: false), isTrue);
    expect(tracker.shouldPlay('outgoing-id', recent: false), isTrue);

    tracker.markPlayed('outgoing-id');
    expect(tracker.shouldPlay('outgoing-id', recent: true), isFalse);

    expect(tracker.shouldPlay('recent-incoming-id', recent: true), isTrue);
    tracker.markPlayed('recent-incoming-id');
    expect(tracker.shouldPlay('recent-incoming-id', recent: true), isFalse);
    expect(tracker.shouldPlay('old-message-id', recent: false), isFalse);
  });

  testWidgets('emoji sticker plays once and stays at its final scale', (
    tester,
  ) async {
    final binding = TestWidgetsFlutterBinding.ensureInitialized();
    binding.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(
          disableAnimations: false,
          reduceMotion: false,
        );
    addTearDown(binding.platformDispatcher.clearAccessibilityFeaturesTestValue);
    final media = MediaQueryData(disableAnimations: false);
    Widget app() => MediaQuery(
      data: media,
      child: const Directionality(
        textDirection: TextDirection.ltr,
        child: BuiltinStickerMotion(
          playOnce: true,
          child: SizedBox.square(dimension: 120),
        ),
      ),
    );

    await tester.pumpWidget(app());
    await tester.pump();
    final initial = tester.widget<Transform>(
      find.byKey(const ValueKey('builtin-sticker-scale')),
    );
    expect(initial.transform.entry(0, 0), closeTo(.25, .01));

    await tester.pump(const Duration(milliseconds: 700));
    final finished = tester.widget<Transform>(
      find.byKey(const ValueKey('builtin-sticker-scale')),
    );
    expect(finished.transform.entry(0, 0), closeTo(1, .001));

    await tester.pumpWidget(app());
    final rebuilt = tester.widget<Transform>(
      find.byKey(const ValueKey('builtin-sticker-scale')),
    );
    expect(rebuilt.transform.entry(0, 0), closeTo(1, .001));
  });

  testWidgets('sticker entrance waits for the image frame', (tester) async {
    final binding = TestWidgetsFlutterBinding.ensureInitialized();
    binding.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(
          disableAnimations: false,
          reduceMotion: false,
        );
    addTearDown(binding.platformDispatcher.clearAccessibilityFeaturesTestValue);

    var plays = 0;
    Widget app(bool ready) => Directionality(
      textDirection: TextDirection.ltr,
      child: BuiltinStickerMotion(
        playOnce: true,
        ready: ready,
        onPlayed: () => plays++,
        child: const SizedBox.square(dimension: 120),
      ),
    );

    await tester.pumpWidget(app(false));
    await tester.pump(const Duration(milliseconds: 800));
    var scale = tester.widget<Transform>(
      find.byKey(const ValueKey('builtin-sticker-scale')),
    );
    expect(scale.transform.entry(0, 0), closeTo(.25, .01));
    expect(plays, 0);

    await tester.pumpWidget(app(true));
    await tester.pump();
    scale = tester.widget<Transform>(
      find.byKey(const ValueKey('builtin-sticker-scale')),
    );
    expect(scale.transform.entry(0, 0), closeTo(.25, .01));
    expect(plays, 1);

    await tester.pump(const Duration(milliseconds: 700));
    scale = tester.widget<Transform>(
      find.byKey(const ValueKey('builtin-sticker-scale')),
    );
    expect(scale.transform.entry(0, 0), closeTo(1, .001));
    expect(plays, 1);
  });

  testWidgets('emoji sticker skips motion when animations are disabled', (
    tester,
  ) async {
    final binding = TestWidgetsFlutterBinding.ensureInitialized();
    binding.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(disableAnimations: true);
    addTearDown(binding.platformDispatcher.clearAccessibilityFeaturesTestValue);
    await tester.pumpWidget(
      MediaQuery(
        data: const MediaQueryData(reduceMotion: true),
        child: const Directionality(
          textDirection: TextDirection.ltr,
          child: BuiltinStickerMotion(
            playOnce: true,
            child: SizedBox.square(dimension: 120),
          ),
        ),
      ),
    );
    final reduced = tester.widget<Transform>(
      find.byKey(const ValueKey('builtin-sticker-scale')),
    );
    expect(reduced.transform.entry(0, 0), closeTo(1, .001));
  });

  testWidgets('emoji sticker skips motion for iOS reduce-motion setting', (
    tester,
  ) async {
    final binding = TestWidgetsFlutterBinding.ensureInitialized();
    binding.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(
          disableAnimations: false,
          reduceMotion: false,
        );
    addTearDown(binding.platformDispatcher.clearAccessibilityFeaturesTestValue);
    await tester.pumpWidget(
      MediaQuery(
        data: const MediaQueryData(reduceMotion: true),
        child: const Directionality(
          textDirection: TextDirection.ltr,
          child: BuiltinStickerMotion(
            playOnce: true,
            child: SizedBox.square(dimension: 120),
          ),
        ),
      ),
    );
    final reduced = tester.widget<Transform>(
      find.byKey(const ValueKey('builtin-sticker-scale')),
    );
    expect(reduced.transform.entry(0, 0), closeTo(1, .001));
  });

  test('illustrated stickers are sent as files within the limits', () async {
    for (final sticker in builtinStickers.where((item) => item.illustrated)) {
      final webp = await loadIllustratedSticker(sticker);
      expect(String.fromCharCodes(webp, 8, 12), 'WEBP', reason: sticker.id);
      expect(webp.length, lessThan(512 << 10), reason: sticker.id);
      final codec = await ui.instantiateImageCodec(webp);
      final image = (await codec.getNextFrame()).image;
      expect(codec.frameCount, 1);
      expect(image.width, inInclusiveRange(300, 512), reason: sticker.id);
      expect(image.height, inInclusiveRange(300, 512), reason: sticker.id);
      image.dispose();
      codec.dispose();
    }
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
