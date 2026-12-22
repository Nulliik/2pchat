import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:twopchat_preview/l10n/app_localizations.dart';
import 'package:twopchat_preview/pictures/cutout.dart';
import 'package:twopchat_preview/pictures/cutout_page.dart';
import 'package:twopchat_preview/pictures/picture_edit.dart';
import 'package:twopchat_preview/stickers/sticker_packs.dart';
import 'package:twopchat_preview/stickers/sticker_sheet.dart';

/// A red box with a hole on white. The hole is white too.
Future<ui.Image> _picture() async {
  final recorder = ui.PictureRecorder();
  ui.Canvas(recorder)
    ..drawColor(const Color(0xFFFFFFFF), BlendMode.src)
    ..drawRect(
      const Rect.fromLTRB(20, 20, 80, 80),
      Paint()..color = const Color(0xFFD00000),
    )
    ..drawRect(
      const Rect.fromLTRB(40, 40, 60, 60),
      Paint()..color = const Color(0xFFFFFFFF),
    );
  return recorder.endRecording().toImage(100, 100);
}

void main() {
  test('recent sticker references move to the front and stay bounded', () {
    expect(
      rememberStickerReference(['b:moods:love', 'p:pack:one'], 'p:pack:one'),
      ['p:pack:one', 'b:moods:love'],
    );
    expect(rememberStickerReference(['a', 'b', 'c'], 'd', limit: 3), [
      'd',
      'a',
      'b',
    ]);
  });

  test('favorite sticker references toggle without changing their order', () {
    expect(toggleStickerReference(['a', 'b'], 'c'), ['a', 'b', 'c']);
    expect(toggleStickerReference(['a', 'b', 'c'], 'b'), ['a', 'c']);
    const builtin = (
      pack: 'moods',
      id: 'love',
      emoji: '❤️',
      color: 0,
      illustrated: false,
    );
    expect(
      stickerReference((pack: null, sticker: null, builtin: builtin)),
      'b:moods:love',
    );
  });

  testWidgets('cutting out removes what was asked for', (tester) async {
    await tester.runAsync(() async {
      final cutout = await Cutout.of(await _picture());
      int alpha(int x, int y) => cutout.pixels[(y * 100 + x) * 4 + 3];

      cutout.checkpoint();
      cutout.eraseBackground(28);
      expect(alpha(2, 2), 0);
      expect(alpha(97, 97), 0);
      expect(alpha(30, 30), 255);
      expect(alpha(50, 50), 255, reason: 'the hole is not connected');
      cutout.eraseAt(50, 50, 28);
      expect(alpha(50, 50), 0);
      expect(alpha(30, 30), 255);
      cutout.eraseAt(50, 50, 28); // nothing to erase
      cutout.eraseAt(-1, 500, 28);

      cutout.brush(30, 30, 5, restore: false);
      expect(alpha(30, 30), 0);
      expect(alpha(36, 30), 255);
      cutout.brush(30, 30, 5, restore: true);
      expect(alpha(30, 30), 255);
      cutout.brush(0, 0, 8, restore: true); // beyond the edge
      expect(alpha(1, 1), 255);
      cutout.undo();
      expect(alpha(2, 2), 255);
      expect(cutout.canUndo, isFalse);

      cutout.keepInside(const [Offset(10, 10), Offset(90, 10), Offset(10, 90)]);
      expect(alpha(20, 20), 255);
      expect(alpha(80, 80), 0);
      expect(alpha(5, 5), 0);
      cutout.keepInside(const [Offset.zero]);
      cutout.reset();
      expect(alpha(80, 80), 255);

      // The outline is white, outside the box, and within the same size.
      cutout.eraseBackground(28);
      final image = (await decodePicture(
        await cutout.render(512, outline: true),
      ))!;
      expect((image.width, image.height), (100, 100));
      final data = (await image.toByteData())!;
      Color at(int x, int y) {
        final i = (y * 100 + x) * 4;
        return Color.fromARGB(
          data.getUint8(i + 3),
          data.getUint8(i),
          data.getUint8(i + 1),
          data.getUint8(i + 2),
        );
      }

      expect(at(30, 50), const Color(0xFFD00000));
      expect(at(2, 2).a, 0);
      expect(at(21, 50), const Color(0xFFFFFFFF));
    });
  });

  testWidgets('the cut out page changes the picture and returns it', (
    tester,
  ) async {
    final cutout = (await tester.runAsync(
      () async => Cutout.of(await _picture()),
    ))!;
    CutoutResult? result;
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () async => result = await Navigator.push(
              context,
              MaterialPageRoute<CutoutResult>(
                builder: (_) => CutoutPage(cutout: cutout),
              ),
            ),
            child: const Text('open'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    final auto = find.byKey(const ValueKey('cutout-auto'));
    await tester.ensureVisible(auto);
    await tester.tap(auto);
    expect(cutout.pixels[3], 0);
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('cutout-undo')));
    expect(cutout.pixels[3], 255);

    final picture = find.byKey(const ValueKey('cutout-picture'));
    final eraser = find.byKey(const ValueKey('cutout-eraser'));
    await tester.ensureVisible(eraser);
    await tester.tap(eraser);
    await tester.pump();
    await tester.drag(picture, const Offset(60, 0));
    expect(cutout.pixels[(50 * 100 + 50) * 4 + 3], 0);
    final lasso = find.byKey(const ValueKey('cutout-lasso'));
    await tester.ensureVisible(lasso);
    await tester.tap(lasso);
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('cutout-outline')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('cutout-done')));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    final png = await tester.runAsync(() => result!(64));
    expect((await tester.runAsync(() => decodePicture(png!)))!.width, 64);
  });

  test('stickers are suggested by emoji and by name', () {
    const mine = StickerPack(
      key: 'k',
      id: 'p',
      title: 'T',
      author: 'A',
      stickers: [
        (id: 'one', emoji: '❤️', meta: 'm'),
        (id: 'two', emoji: '', meta: 'n'),
      ],
    );
    List<String> found(String text) => [
      for (final (:choice, :whole) in suggestStickers(text, const [mine]))
        '${choice.builtin?.id ?? choice.sticker!.id}${whole ? '!' : ''}',
    ];
    expect(found('❤'), ['love!', 'one!']);
    expect(found('Привет 😂'), ['laugh']);
    expect(found('pan'), isEmpty);
    expect(found('pa'), isEmpty);
    expect(found('😏'), contains('smug_cat!'));
    expect(found('cry'), ['crying_cat!']);
    expect(found('   '), isEmpty);
    expect(found('no stickers here'), isEmpty);
    expect(
      suggestStickers('❤', [for (var i = 0; i < 99; i++) mine]),
      hasLength(24),
    );
  });

  test('emoji search checks built-in and custom sticker metadata', () {
    const custom = StickerPack(
      key: 'k',
      id: 'p',
      title: 'T',
      author: 'A',
      stickers: [
        (id: 'one', emoji: '❤️', meta: 'm'),
        (id: 'two', emoji: '🐈', meta: 'n'),
      ],
    );
    expect(
      [
        for (final choice in searchStickersByEmoji('❤', const [custom]))
          choice.builtin?.id ?? choice.sticker!.id,
      ],
      ['love', 'one'],
    );
    expect(searchStickersByEmoji(' ', const [custom]), isEmpty);
    expect(searchStickersByEmoji('🦊', const [custom]), isEmpty);
    expect(
      searchStickersByEmoji('❤︎', const [
        custom,
      ]).map((choice) => choice.builtin?.id ?? choice.sticker!.id),
      ['love', 'one'],
    );
  });
}
