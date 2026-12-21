import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:twopchat_preview/l10n/app_localizations.dart';
import 'package:twopchat_preview/messenger/contact_history.dart';
import 'package:twopchat_preview/messenger/pinned_message_banner.dart';
import 'package:twopchat_preview/theme/twopchat_theme.dart';

void main() {
  for (final brightness in Brightness.values) {
    testWidgets('empty chat hint stays legible in $brightness theme', (
      tester,
    ) async {
      final controller = ScrollController();
      addTearDown(controller.dispose);
      final theme = brightness == Brightness.dark
          ? twopchatTheme(Brightness.dark, amoled: true)
          : twopchatTheme(Brightness.light);
      await tester.pumpWidget(
        MaterialApp(
          theme: twopchatTheme(Brightness.light),
          darkTheme: theme,
          themeMode: brightness == Brightness.dark
              ? ThemeMode.dark
              : ThemeMode.light,
          locale: const Locale('en'),
          localizationsDelegates: const [
            AppLocalizations.delegate,
            ...GlobalMaterialLocalizations.delegates,
          ],
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: ColoredBox(
              color: const Color(0xfff4bd25),
              child: ContactHistory(
                controller: controller,
                itemCount: 0,
                itemBuilder: (_, _) => const SizedBox.shrink(),
                hasMore: false,
                onOlder: null,
              ),
            ),
          ),
        ),
      );

      final surface = tester.widget<Material>(
        find.byKey(const ValueKey('contact-empty-hint-surface')),
      );
      expect(surface.color, theme.colorScheme.surface);
      final hint = tester.widget<Text>(
        find.text('Write your first message below.'),
      );
      expect(hint.style?.color, theme.colorScheme.onSurface);
    });
  }

  testWidgets('latest-message button has a large circular touch target', (
    tester,
  ) async {
    var taps = 0;
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: const [
          AppLocalizations.delegate,
          ...GlobalMaterialLocalizations.delegates,
        ],
        supportedLocales: AppLocalizations.supportedLocales,
        locale: const Locale('en'),
        home: Scaffold(
          body: ContactHistory(
            controller: ScrollController(),
            itemCount: 1,
            itemBuilder: (_, _) => const Text('Message'),
            hasMore: false,
            onOlder: null,
            onLatest: () => taps++,
          ),
        ),
      ),
    );

    final button = find.byKey(const ValueKey('contact-latest'));
    expect(tester.getSize(button), const Size(56, 56));
    expect(
      tester.widget<FloatingActionButton>(button).shape,
      const CircleBorder(),
    );
    await tester.tap(button);
    expect(taps, 1);
  });

  testWidgets(
    'pinned-message banner labels the preview and supports unpinning',
    (tester) async {
      var jumps = 0;
      var unpins = 0;
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: const [
            AppLocalizations.delegate,
            ...GlobalMaterialLocalizations.delegates,
          ],
          supportedLocales: AppLocalizations.supportedLocales,
          locale: const Locale('en'),
          home: Scaffold(
            body: PinnedMessageBanner(
              key: const ValueKey('pinned-test'),
              preview: 'Meet at six',
              onTap: () => jumps++,
              onUnpin: () => unpins++,
            ),
          ),
        ),
      );

      expect(find.text('Pinned message'), findsOneWidget);
      expect(find.text('Meet at six'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('pinned-test')));
      await tester.tap(find.byTooltip('Unpin'));
      expect(jumps, 1);
      expect(unpins, 1);
    },
  );

  testWidgets('reply swipe follows message side and triggers reply', (
    tester,
  ) async {
    var replies = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Column(
            children: [
              SwipeReply(
                key: const ValueKey('incoming'),
                onReply: () => replies++,
                child: const Text('Incoming'),
              ),
              SwipeReply(
                key: const ValueKey('outgoing'),
                outgoing: true,
                onReply: () => replies++,
                child: const Text('Outgoing'),
              ),
            ],
          ),
        ),
      ),
    );
    // The other way does nothing.
    await tester.drag(find.text('Incoming'), const Offset(-250, 0));
    await tester.drag(find.text('Outgoing'), const Offset(250, 0));
    await tester.pumpAndSettle();
    expect(replies, 0);

    await tester.drag(find.text('Incoming'), const Offset(250, 0));
    await tester.pumpAndSettle();
    expect(replies, 1);
    await tester.drag(find.text('Outgoing'), const Offset(-250, 0));
    await tester.pumpAndSettle();
    expect(replies, 2);
    expect(find.text('Incoming'), findsOneWidget);
    expect(find.text('Outgoing'), findsOneWidget);
  });
}
