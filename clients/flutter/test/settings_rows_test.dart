import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:twopchat_preview/l10n/app_localizations.dart';
import 'package:twopchat_preview/messenger/settings_page.dart';

void main() {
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
    expect(find.byIcon(Icons.check_rounded), findsOneWidget);
  });
}
