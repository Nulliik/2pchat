import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:twopchat_preview/l10n/app_localizations.dart';
import 'package:twopchat_preview/keyboard_privacy.dart';
import 'package:twopchat_preview/messenger/settings_page.dart';

void main() {
  test('incognito keyboard defaults on unless explicitly disabled', () {
    expect(keyboardPrivacyPreference({}), isTrue);
    expect(keyboardPrivacyPreference({'incognitoKeyboard': false}), isFalse);
    expect(keyboardPrivacyPreference({'incognitoKeyboard': true}), isTrue);
  });

  testWidgets('settings rows are as high as each other on a desktop', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    await tester.binding.setSurfaceSize(const Size(1000, 1400));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      MaterialApp(
        // The system language: no choice was made.
        locale: const Locale('ru'),
        localizationsDelegates: const [
          AppLocalizations.delegate,
          ...GlobalMaterialLocalizations.delegates,
        ],
        supportedLocales: AppLocalizations.supportedLocales,
        theme: ThemeData(visualDensity: VisualDensity.compact),
        themeMode: ThemeMode.dark,
        home: SettingsPage(
          notifications: null,
          background: null,
          onBack: () {},
          themeMode: ThemeMode.dark,
          onThemeModeChanged: (_) {},
          onAccentChanged: (_) {},
          onAmoledChanged: (_) {},
          onReduceMotionChanged: (_) {},
          locale: const Locale('ru'),
          onLocaleChanged: (_) {},
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('settings-theme-mode')), findsNothing);
    expect(find.text('Тёмная · Мятный'), findsOneWidget);
    await tester.tap(
      find.byKey(const ValueKey('settings-appearance-category')),
    );
    await tester.pumpAndSettle();
    final heights = [
      for (final key in [
        'settings-theme-mode',
        'settings-accent',
        'settings-amoled',
        'settings-reduce-motion',
      ])
        tester.getSize(find.byKey(ValueKey(key))).height,
    ];
    // A row with a switch and no subtitle is no lower than the others, and
    // leaves room around its 40-pixel icon.
    final low = heights.reduce((a, b) => a < b ? a : b);
    final high = heights.reduce((a, b) => a > b ? a : b);
    expect(low, greaterThanOrEqualTo(56), reason: '$heights');
    expect(high - low, lessThanOrEqualTo(4), reason: '$heights');
    expect(find.text('Оформление'), findsOneWidget);
    await tester.tap(find.byTooltip('Назад'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('settings-theme-mode')), findsNothing);
    expect(
      find.byKey(const ValueKey('settings-appearance-category')),
      findsOneWidget,
    );
    await tester.tap(find.byKey(const ValueKey('settings-language-category')));
    await tester.pumpAndSettle();
    expect(find.text('Язык'), findsOneWidget);
    expect(find.byKey(const ValueKey('settings-language-ru')), findsOneWidget);
    expect(find.byKey(const ValueKey('settings-language-en')), findsOneWidget);
    for (final language in ['de', 'es', 'fr', 'pt', 'tr']) {
      expect(find.byKey(ValueKey('settings-language-$language')), findsOneWidget);
    }
    expect(find.byIcon(Icons.check_rounded), findsOneWidget);
  });

  testWidgets('the router port can be opened automatically from settings', (
    tester,
  ) async {
    final asked = <bool>[];
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('ru'),
        localizationsDelegates: const [
          AppLocalizations.delegate,
          ...GlobalMaterialLocalizations.delegates,
        ],
        supportedLocales: AppLocalizations.supportedLocales,
        home: SettingsPage(
          notifications: null,
          background: null,
          onBack: () {},
          onNetwork: () {},
          portMapping: false,
          onPortMappingChanged: asked.add,
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('settings-network-category')));
    await tester.pumpAndSettle();
    final row = find.byKey(const ValueKey('settings-port-mapping'));
    expect(row, findsOneWidget);
    expect(
      find.text('Автоматически открывать порт на роутере'),
      findsOneWidget,
    );
    await tester.tap(row);
    await tester.pumpAndSettle();
    expect(asked, [true]);
    expect(tester.widget<SwitchListTile>(row).value, isTrue);
  });

  testWidgets('network troubleshooting tips can be turned off', (tester) async {
    var hints = true;
    await tester.pumpWidget(
      StatefulBuilder(
        builder: (context, setState) => MaterialApp(
          locale: const Locale('ru'),
          localizationsDelegates: const [
            AppLocalizations.delegate,
            ...GlobalMaterialLocalizations.delegates,
          ],
          supportedLocales: AppLocalizations.supportedLocales,
          home: SettingsPage(
            notifications: null,
            background: null,
            onBack: () {},
            onNetwork: () {},
            networkHints: hints,
            onNetworkHintsChanged: (value) => setState(() => hints = value),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('settings-network-category')));
    await tester.pumpAndSettle();
    final row = find.byKey(const ValueKey('settings-network-hints'));
    expect(row, findsOneWidget);
    expect(tester.widget<SwitchListTile>(row).value, isTrue);
    await tester.tap(row);
    await tester.pumpAndSettle();
    expect(hints, isFalse);
    expect(tester.widget<SwitchListTile>(row).value, isFalse);
  });

  testWidgets('keyboard privacy shares the privacy section with app lock', (
    tester,
  ) async {
    var enabled = true;
    var lockOpened = false;
    await tester.pumpWidget(
      StatefulBuilder(
        builder: (context, setState) => KeyboardPrivacyScope(
          enabled: enabled,
          supported: true,
          onChanged: (value) => setState(() => enabled = value),
          child: MaterialApp(
            locale: const Locale('en'),
            localizationsDelegates: const [
              AppLocalizations.delegate,
              ...GlobalMaterialLocalizations.delegates,
            ],
            supportedLocales: AppLocalizations.supportedLocales,
            home: SettingsPage(
              notifications: null,
              background: null,
              onBack: () {},
              onLock: () => lockOpened = true,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Privacy'), findsOneWidget);
    expect(find.byKey(const ValueKey('settings-lock')), findsNothing);
    expect(
      find.byKey(const ValueKey('settings-incognito-keyboard')),
      findsNothing,
    );
    await tester.tap(find.byKey(const ValueKey('settings-privacy-category')));
    await tester.pumpAndSettle();

    expect(find.text('Privacy'), findsOneWidget);
    final row = find.byKey(const ValueKey('settings-incognito-keyboard'));
    expect(row, findsOneWidget);
    expect(find.byKey(const ValueKey('settings-lock')), findsOneWidget);
    expect(tester.widget<SwitchListTile>(row).value, isTrue);
    await tester.tap(row);
    await tester.pumpAndSettle();
    expect(tester.widget<SwitchListTile>(row).value, isFalse);
    await tester.tap(find.byKey(const ValueKey('settings-lock')));
    expect(lockOpened, isTrue);
  });
}
