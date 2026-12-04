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
          onLocaleChanged: (_) {},
        ),
      ),
    );
    await tester.pumpAndSettle();
    final heights = [
      for (final key in [
        'settings-theme-mode',
        'settings-accent',
        'settings-amoled',
        'settings-reduce-motion',
        'settings-language',
      ])
        tester.getSize(find.byKey(ValueKey(key))).height,
    ];
    // A row with a switch and no subtitle is no lower than the others, and
    // leaves room around its 40-pixel icon.
    final low = heights.reduce((a, b) => a < b ? a : b);
    final high = heights.reduce((a, b) => a > b ? a : b);
    expect(low, greaterThanOrEqualTo(56), reason: '$heights');
    expect(high - low, lessThanOrEqualTo(4), reason: '$heights');
    // The language shown is the one on the screen.
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('settings-language')),
        matching: find.text('Русский'),
      ),
      findsOneWidget,
    );
  });
}
