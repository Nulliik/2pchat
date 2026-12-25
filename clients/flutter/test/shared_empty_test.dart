import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:twopchat_preview/l10n/app_localizations.dart';
import 'package:twopchat_preview/messenger/shared_items.dart';

Widget _app(Widget child, {double text = 1}) => MaterialApp(
  locale: const Locale('ru'),
  supportedLocales: AppLocalizations.supportedLocales,
  localizationsDelegates: const [
    AppLocalizations.delegate,
    ...GlobalMaterialLocalizations.delegates,
  ],
  home: Builder(
    builder: (context) => MediaQuery(
      data: MediaQuery.of(context)
          .copyWith(textScaler: TextScaler.linear(text)),
      child: Scaffold(body: child),
    ),
  ),
);

void main() {
  testWidgets('an empty tab says so in ordinary text', (tester) async {
    for (final kind in SharedKind.values) {
      await tester.pumpWidget(_app(SharedEmptyNote(kind: kind)));
      final title = tester.widget<Text>(find.byType(Text).first);
      final size =
          title.style?.fontSize ??
          Theme.of(tester.element(find.byType(Text).first))
              .textTheme
              .bodyMedium!
              .fontSize!;
      expect(size, lessThanOrEqualTo(16), reason: kind.name);
    }
  });

  testWidgets('large text in a short tab scrolls instead of overflowing', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(320, 220));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      _app(const SharedEmptyNote(kind: SharedKind.voice), text: 2),
    );
    expect(tester.takeException(), isNull);
  });
}
