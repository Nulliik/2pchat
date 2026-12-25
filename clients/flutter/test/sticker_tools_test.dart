import 'dart:ui' as ui;
import 'dart:typed_data';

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

  test('sticker pack attachment names expose only safe pack IDs', () {
    expect(stickerPackFileId('2pstickerpack_animals.2psticker'), 'animals');
    expect(
      stickerPackFileId('2pstickerpack_funny_animals.2psticker'),
      'funny_animals',
    );
    expect(stickerPackFileId('other.2psticker'), isNull);
    expect(stickerPackFileId('2pstickerpack_Animals.2psticker'), isNull);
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

  test('stickers are suggested by emoji found in the draft', () {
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
    expect(found('cry'), isEmpty);
    expect(found('😏'), contains('smug_cat!'));
    expect(found('❤︎'), ['love!', 'one!']);
    expect(found('😂 привет'), ['laugh']);
    expect(found('   '), isEmpty);
    expect(found('no stickers here'), isEmpty);
    expect(
      suggestStickers('❤', [for (var i = 0; i < 99; i++) mine]),
      hasLength(24),
    );
  });

  testWidgets('sticker suggestions update as the draft changes', (
    tester,
  ) async {
    final draft = TextEditingController();
    final packs = _StickerPacks([
      const StickerPack(
        key: 'custom',
        id: 'custom',
        title: 'Custom',
        author: 'Test',
        stickers: [(id: 'custom-heart', emoji: '💛', meta: 'meta')],
      ),
    ]);
    final chosen = <(String, bool)>[];
    addTearDown(() {
      draft.dispose();
      packs.dispose();
    });
    tester.view
      ..physicalSize = const Size(320, 720)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Column(
            children: [
              const Expanded(child: SizedBox()),
              TextField(
                key: const ValueKey('draft-input'),
                controller: draft,
                decoration: const InputDecoration(labelText: 'Message'),
              ),
              StickerSuggestions(
                packs: packs,
                draft: draft,
                onChosen: (choice, {required whole}) => chosen.add((
                  choice.builtin?.id ?? choice.sticker!.id,
                  whole,
                )),
              ),
            ],
          ),
        ),
      ),
    );
    expect(find.byKey(const ValueKey('suggest-laugh')), findsNothing);

    await tester.enterText(find.byKey(const ValueKey('draft-input')), 'Hi 😂');
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('suggest-laugh')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('suggest-laugh')));
    expect(chosen, [('laugh', false)]);

    await tester.enterText(find.byKey(const ValueKey('draft-input')), '💛');
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('suggest-custom-heart')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('suggest-custom-heart')));
    expect(chosen, [('laugh', false), ('custom-heart', true)]);
    expect(tester.takeException(), isNull);

    await tester.enterText(find.byKey(const ValueKey('draft-input')), '');
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('suggest-custom-heart')), findsNothing);
    expect(tester.takeException(), isNull);
  });
}

class _StickerPacks extends ChangeNotifier implements StickerPacks {
  _StickerPacks(this._packs);

  final List<StickerPack> _packs;

  @override
  List<StickerPack> get packs => _packs;

  @override
  Future<Uint8List?> picture(PackSticker sticker) async => null;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
