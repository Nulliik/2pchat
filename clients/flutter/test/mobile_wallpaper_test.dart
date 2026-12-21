import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:twopchat_preview/l10n/app_localizations.dart';
import 'package:twopchat_preview/theme/twopchat_theme.dart';
import 'package:twopchat_preview/wallpaper/chat_wallpapers.dart';
import 'package:twopchat_preview/wallpaper/wallpaper_page.dart';
import 'package:twopchat_preview/wallpaper/wallpaper_presets.dart';

class _Wallpapers extends Fake implements ChatWallpapers {}

void main() {
  testWidgets('wallpaper preview scrolls above both actions on a short phone', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 480);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    await tester.pumpWidget(
      MaterialApp(
        theme: twopchatTheme(Brightness.light),
        locale: const Locale('ru'),
        supportedLocales: AppLocalizations.supportedLocales,
        localizationsDelegates: const [
          AppLocalizations.delegate,
          ...GlobalMaterialLocalizations.delegates,
        ],
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: const TextScaler.linear(1.3)),
          child: child!,
        ),
        home: WallpaperPage(
          wallpapers: _Wallpapers(),
          peer: 'test',
          initial: const ChatWallpaper(),
          picture: Future.value(null),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('wallpaper-me')).hitTestable(),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('wallpaper-both')).hitTestable(),
      findsOneWidget,
    );
    await tester.ensureVisible(find.byKey(const ValueKey('wallpaper-aurora')));
    await tester.tap(find.byKey(const ValueKey('wallpaper-aurora')));
    // The preset is encoded to PNG off the fake clock; wait for it.
    for (
      var i = 0;
      i < 100 && find.text('Затемнение').evaluate().isEmpty;
      i++
    ) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 100)),
      );
      await tester.pump();
    }
    await tester.pumpAndSettle();
    expect(find.text('Затемнение'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('wallpaper-me')).hitTestable(),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('wallpaper-both')).hitTestable(),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('wallpaper page shows a chat sample and named presets', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: twopchatTheme(Brightness.light),
        locale: const Locale('ru'),
        supportedLocales: AppLocalizations.supportedLocales,
        localizationsDelegates: const [
          AppLocalizations.delegate,
          ...GlobalMaterialLocalizations.delegates,
        ],
        home: WallpaperPage(
          wallpapers: _Wallpapers(),
          peer: 'test',
          initial: const ChatWallpaper(),
          picture: Future<Uint8List?>.value(Uint8List(0)),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Понял, спасибо!'), findsOneWidget);
    expect(find.text('Напиши, когда будет удобно.'), findsOneWidget);
    expect(find.text('Хорошо.'), findsOneWidget);
    expect(find.text('Затемнение'), findsOneWidget);
    for (final preset in WallpaperPreset.values) {
      expect(find.byKey(ValueKey('wallpaper-${preset.name}')), findsOneWidget);
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets('local group wallpaper saves only for this device', (
    tester,
  ) async {
    Uint8List? saved;
    await tester.pumpWidget(
      MaterialApp(
        theme: twopchatTheme(Brightness.light),
        locale: const Locale('ru'),
        supportedLocales: AppLocalizations.supportedLocales,
        localizationsDelegates: const [
          AppLocalizations.delegate,
          ...GlobalMaterialLocalizations.delegates,
        ],
        home: WallpaperPage(
          wallpapers: _Wallpapers(),
          peer: 'group',
          initial: const ChatWallpaper(),
          picture: Future.value(null),
          localOnly: true,
          apply: ({png, required dim, required blur}) async {
            saved = png;
          },
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.byKey(const ValueKey('wallpaper-aurora')));
    await tester.tap(find.byKey(const ValueKey('wallpaper-aurora')));
    for (
      var i = 0;
      i < 100 && find.text('Затемнение').evaluate().isEmpty;
      i++
    ) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump();
    }
    await tester.pumpAndSettle();

    expect(find.text('Только для меня'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('wallpaper-both')));
    await tester.pumpAndSettle();

    expect(saved, isNotNull);
    expect(saved, isNotEmpty);
    expect(find.byType(WallpaperPage), findsNothing);
    expect(tester.takeException(), isNull);
  });

  test('built-in wallpapers render as distinct PNG images', () async {
    final images = <String>[];
    for (final preset in WallpaperPreset.values) {
      final png = await renderWallpaperPreset(preset, const Size(90, 160));
      expect(png.take(8), [137, 80, 78, 71, 13, 10, 26, 10]);
      images.add(base64Encode(png));
    }
    expect(images.toSet(), hasLength(WallpaperPreset.values.length));
  });
}
