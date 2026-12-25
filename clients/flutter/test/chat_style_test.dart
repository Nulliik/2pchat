import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:twopchat_preview/chat/composer_style.dart';
import 'package:twopchat_preview/chat/message_bubble.dart';
import 'package:twopchat_preview/theme/twopchat_theme.dart';

void main() {
  test('light palette keeps text readable on every surface', () {
    double contrast(Color first, Color second) {
      final luminances = [first.computeLuminance(), second.computeLuminance()]
        ..sort();
      return (luminances.last + 0.05) / (luminances.first + 0.05);
    }

    for (final accent in TwopchatAccent.values) {
      final colors = twopchatTheme(
        Brightness.light,
        accent: accent,
      ).colorScheme;
      for (final surface in [
        colors.surface,
        colors.surfaceContainerLow,
        colors.surfaceContainer,
        colors.surfaceContainerHigh,
        colors.surfaceContainerHighest,
      ]) {
        expect(
          contrast(colors.onSurface, surface),
          greaterThanOrEqualTo(4.5),
          reason: '${accent.name}: onSurface on $surface',
        );
        expect(
          contrast(colors.onSurfaceVariant, surface),
          greaterThanOrEqualTo(4.5),
          reason: '${accent.name}: onSurfaceVariant on $surface',
        );
      }
      for (final (foreground, background, name) in [
        (colors.onPrimary, colors.primary, 'onPrimary on primary'),
        (
          colors.onPrimaryContainer,
          colors.primaryContainer,
          'onPrimaryContainer on primaryContainer',
        ),
        (
          colors.onSecondaryContainer,
          colors.secondaryContainer,
          'onSecondaryContainer on secondaryContainer',
        ),
        (
          colors.onTertiaryContainer,
          colors.tertiaryContainer,
          'onTertiaryContainer on tertiaryContainer',
        ),
      ]) {
        expect(
          contrast(foreground, background),
          greaterThanOrEqualTo(4.5),
          reason: '${accent.name}: $name',
        );
      }
      // Field borders are a control boundary, not a hairline divider.
      for (final surface in [colors.surface, colors.surfaceContainerHigh]) {
        expect(
          contrast(colors.outline, surface),
          greaterThanOrEqualTo(3),
          reason: '${accent.name}: outline on $surface',
        );
      }
    }
  });

  test('system bars keep icons readable in both themes', () {
    final light = twopchatSystemOverlayStyle(Brightness.light);
    expect(light.statusBarIconBrightness, Brightness.dark);
    expect(light.statusBarBrightness, Brightness.light);
    expect(light.systemNavigationBarIconBrightness, Brightness.dark);
    final dark = twopchatSystemOverlayStyle(Brightness.dark);
    expect(dark.statusBarIconBrightness, Brightness.light);
    expect(dark.statusBarBrightness, Brightness.dark);
    expect(dark.systemNavigationBarIconBrightness, Brightness.light);
  });

  test('fixed accents are distinct and AMOLED applies only to dark mode', () {
    final accents = TwopchatAccent.values;
    for (final brightness in Brightness.values) {
      expect({
        for (final accent in accents)
          twopchatTheme(brightness, accent: accent).colorScheme.primary,
      }, hasLength(accents.length));
    }
    for (final accent in accents) {
      final light = twopchatTheme(Brightness.light, accent: accent);
      final amoled = twopchatTheme(
        Brightness.light,
        accent: accent,
        amoled: true,
      );
      expect(amoled.colorScheme, light.colorScheme);
      expect(amoled.scaffoldBackgroundColor, light.scaffoldBackgroundColor);
    }
  });

  final variants = [
    for (final accent in TwopchatAccent.values) ...[
      (accent, Brightness.light, false),
      (accent, Brightness.dark, false),
      (accent, Brightness.dark, true),
    ],
  ];
  for (final (accent, brightness, amoled) in variants) {
    final mode = amoled ? 'AMOLED' : brightness.name;
    testWidgets('${accent.name} chat fits a narrow window in $mode', (
      tester,
    ) async {
      await tester.binding.setSurfaceSize(const Size(320, 600));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final theme = twopchatTheme(brightness, accent: accent, amoled: amoled);
      expect(theme.scaffoldBackgroundColor == Colors.black, amoled);
      await tester.pumpWidget(
        MaterialApp(
          theme: theme,
          home: Builder(
            builder: (context) => MediaQuery(
              data: MediaQuery.of(context)
                  .copyWith(textScaler: TextScaler.linear(1.6)),
              child: Scaffold(
                body: Column(
                  children: [
                    const MessageBubble(
                      text: 'A longer message that wraps on a narrow screen.',
                      quote: 'An earlier message',
                      status: 'Delivered',
                      outgoing: true,
                    ),
                    const MessageBubble(
                      text: 'Attachment',
                      body: Text('Attachment preview'),
                      outgoing: true,
                    ),
                    const Spacer(),
                    TextField(
                      decoration: composerDecoration(context, 'Message'),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
      expect(tester.takeException(), isNull);

      final gradient = tester
          .widgetList<Container>(
            find.descendant(
              of: find.byType(MessageBubble),
              matching: find.byType(Container),
            ),
          )
          .map((widget) => widget.decoration)
          .whereType<BoxDecoration>()
          .map((decoration) => decoration.gradient)
          .whereType<LinearGradient>()
          .single;
      final text = theme.colorScheme.onPrimary.computeLuminance();
      for (final background in gradient.colors) {
        final fill = background.computeLuminance();
        expect(
          (max(text, fill) + 0.05) / (min(text, fill) + 0.05),
          greaterThanOrEqualTo(4.5),
        );
      }
      await tester.enterText(find.byType(TextField), 'Reply');
      expect(find.text('Reply'), findsOneWidget);
    });
  }
}
