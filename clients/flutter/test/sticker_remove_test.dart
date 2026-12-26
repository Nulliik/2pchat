import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:twopchat_preview/l10n/app_localizations.dart';
import 'package:twopchat_preview/messenger/messenger_hub.dart';
import 'package:twopchat_preview/stickers/sticker_packs.dart';
import 'package:twopchat_preview/stickers/sticker_sheet.dart';

void main() {
  const first = (id: 'first', emoji: '🙂', meta: 'meta-first');
  const second = (id: 'second', emoji: '🔥', meta: 'meta-second');
  const tile = ValueKey('sticker-custom-first');

  // An endless progress bar runs under an open menu.
  Future<void> settle(WidgetTester tester) async {
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    await tester.pump(const Duration(seconds: 1));
  }

  Future<_Packs> open(WidgetTester tester) async {
    tester.view
      ..physicalSize = const Size(360, 720)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final packs = _Packs(
      const StickerPack(
        key: 'custom',
        id: 'custom',
        title: 'Custom',
        author: 'Test',
        stickers: [first, second],
      ),
    );
    addTearDown(packs.dispose);
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('ru'),
        supportedLocales: AppLocalizations.supportedLocales,
        localizationsDelegates: const [
          AppLocalizations.delegate,
          ...GlobalMaterialLocalizations.delegates,
        ],
        home: Scaffold(body: StickerSheet(hub: _Hub(packs))),
      ),
    );
    await settle(tester);
    return packs;
  }

  Future<void> openPack(WidgetTester tester) async {
    await tester.tap(find.byKey(const ValueKey('pack-Custom')));
    await settle(tester);
  }

  testWidgets('holding a sticker of a pack offers to remove only it', (
    tester,
  ) async {
    final packs = await open(tester);
    await openPack(tester);
    await tester.longPress(find.byKey(tile));
    await settle(tester);
    await tester.tap(find.byKey(const ValueKey('peek-remove')));
    await settle(tester);
    expect(find.text('Удалить стикер'), findsNWidgets(2));
    expect(packs.stickers, [first, second]);

    await tester.tap(find.byKey(const ValueKey('confirm-remove')));
    await settle(tester);
    expect(packs.stickers, [second]);
    expect(find.byKey(tile), findsNothing);
    expect(find.byKey(const ValueKey('sticker-custom-second')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a cancelled removal keeps the sticker', (tester) async {
    final packs = await open(tester);
    await openPack(tester);
    await tester.longPress(find.byKey(tile));
    await settle(tester);
    await tester.tap(find.byKey(const ValueKey('peek-remove')));
    await settle(tester);
    await tester.tap(find.text('Отмена'));
    await settle(tester);
    expect(packs.stickers, [first, second]);
    expect(find.byKey(tile), findsOneWidget);
  });

  testWidgets('recent stickers are not removed from their pack', (
    tester,
  ) async {
    await open(tester);
    await tester.longPress(find.byKey(tile));
    await settle(tester);
    expect(find.byKey(const ValueKey('peek-favorite')), findsOneWidget);
    expect(find.byKey(const ValueKey('peek-remove')), findsNothing);
  });
}

class _Hub extends Fake implements MessengerHub {
  _Hub(this.stickers);

  @override
  final StickerPacks stickers;
}

class _Packs extends ChangeNotifier implements StickerPacks {
  _Packs(this._pack);

  StickerPack _pack;

  List<PackSticker> get stickers => _pack.stickers;

  @override
  List<StickerPack> get packs => [_pack];

  @override
  StickerPack? pack(String key) => key == _pack.key ? _pack : null;

  @override
  List<StickerChoice> get recent => [
    (pack: _pack, sticker: _pack.stickers.first, builtin: null),
  ];

  @override
  List<StickerChoice> get favorites => const [];

  @override
  bool isFavorite(StickerChoice choice) => false;

  @override
  Future<Uint8List?> picture(PackSticker sticker) async => null;

  @override
  Future<void> removeSticker(String key, PackSticker sticker) async {
    _pack = _pack.copyWith(
      stickers: [
        for (final s in _pack.stickers)
          if (s != sticker) s,
      ],
    );
    notifyListeners();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
