import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:twopchat_preview/l10n/app_localizations.dart';
import 'package:twopchat_preview/messenger/messenger_hub.dart';
import 'package:twopchat_preview/profile/preview_profile.dart';
import 'package:twopchat_preview/stickers/builtin_stickers.dart';
import 'package:twopchat_preview/stickers/sticker_sheet.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('holding a sticker shows it big; sliding shows the next', (
    tester,
  ) async {
    final directory = await Directory.systemTemp.createTemp('2pchat-peek-');
    final hub = await MessengerHub.open(_TestProfile(directory));
    addTearDown(() async {
      await hub.close();
      await directory.delete(recursive: true);
    });
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('en'),
        supportedLocales: AppLocalizations.supportedLocales,
        localizationsDelegates: const [
          AppLocalizations.delegate,
          ...GlobalMaterialLocalizations.delegates,
        ],
        home: Scaffold(body: StickerSheet(hub: hub)),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byIcon(Icons.access_time_rounded), findsOneWidget);

    await tester.enterText(find.byKey(const ValueKey('sticker-search')), '😂');
    await tester.pumpAndSettle();
    const laugh = 'sticker-builtin-moods-laugh';
    expect(find.byKey(const ValueKey(laugh)), findsOneWidget);
    expect(
      find.byKey(const ValueKey('favorite-builtin-moods-laugh')),
      findsNothing,
    );
    final favoriteGesture = await tester.startGesture(
      tester.getCenter(find.byKey(const ValueKey(laugh))),
    );
    await tester.pump(const Duration(milliseconds: 600));
    expect(
      find.byKey(const ValueKey('sticker-peek-builtin-moods-laugh')),
      findsOneWidget,
    );
    expect(find.byTooltip('Send sticker'), findsOneWidget);
    expect(find.byTooltip('Add to favorites'), findsOneWidget);
    await favoriteGesture.up();
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('peek-favorite')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('pack-Favorites')));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Clear search'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey(laugh)), findsOneWidget);
    final open = 'funny_animals';
    await tester.tap(find.byKey(const ValueKey('pack-funny animals')));
    await tester.pumpAndSettle();
    final [first, second, ...] = [
      for (final sticker in builtinStickers)
        if (sticker.pack == open) sticker,
    ];
    Finder tile(BuiltinSticker s) =>
        find.byKey(ValueKey('sticker-builtin-${s.pack}-${s.id}'));
    Finder peek(BuiltinSticker s) =>
        find.byKey(ValueKey('sticker-peek-builtin-${s.pack}-${s.id}'));

    final gesture = await tester.startGesture(tester.getCenter(tile(first)));
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pumpAndSettle();
    expect(peek(first), findsOneWidget);

    await gesture.moveTo(tester.getCenter(tile(second)));
    await tester.pumpAndSettle();
    expect(peek(first), findsNothing);
    expect(peek(second), findsOneWidget);

    // Letting go only closes it: nothing is sent.
    await gesture.up();
    await tester.pumpAndSettle();
    expect(peek(second), findsNothing);
    expect(find.byType(StickerSheet), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  }, skip: !Platform.isWindows);
}

class _TestProfile extends PreviewProfile {
  const _TestProfile(this.folder);

  final Directory folder;

  @override
  Future<Directory> directory() async => folder;
}
