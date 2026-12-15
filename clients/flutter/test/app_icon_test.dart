import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:twopchat_preview/l10n/app_localizations.dart';
import 'package:twopchat_preview/messenger/app_icon_page.dart';

void main() {
  testWidgets('choosing a launcher icon switches the alias', (tester) async {
    const channel = MethodChannel('test/app_icon');
    var current = 'default';
    final calls = <MethodCall>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
      call,
    ) async {
      calls.add(call);
      switch (call.method) {
        case 'appIcon':
          return {
            'current': current,
            'available': [for (final icon in LauncherIcon.values) icon.id],
          };
        case 'setAppIcon':
          current = (call.arguments as Map)['id'] as String;
          return null;
      }
      return null;
    });
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        channel,
        null,
      ),
    );
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('ru'),
        localizationsDelegates: const [
          AppLocalizations.delegate,
          ...GlobalMaterialLocalizations.delegates,
        ],
        supportedLocales: AppLocalizations.supportedLocales,
        home: const AppIconPage(icons: AppIcons(channel: channel)),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Значок приложения'), findsOneWidget);
    expect(find.text('Курсы валют'), findsOneWidget);
    for (final icon in LauncherIcon.values) {
      expect(find.byKey(ValueKey('app-icon-${icon.id}')), findsOneWidget);
    }

    await tester.tap(find.byKey(const ValueKey('app-icon-currency')));
    await tester.pumpAndSettle();
    expect(current, 'currency');
    expect(calls.last.method, 'setAppIcon');
    expect(
      find.text(
        'Новый значок может появиться на главном экране через несколько секунд.',
      ),
      findsOneWidget,
    );

    // The chosen icon again changes nothing.
    final count = calls.length;
    await tester.tap(find.byKey(const ValueKey('app-icon-currency')));
    await tester.pumpAndSettle();
    expect(calls.length, count);
  });
}
