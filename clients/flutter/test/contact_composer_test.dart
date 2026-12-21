import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:twopchat_preview/l10n/app_localizations.dart';
import 'package:twopchat_preview/media/voice_composer.dart';
import 'package:twopchat_preview/messenger/contact_composer.dart';
import 'package:twopchat_preview/messenger/messenger_hub.dart';

void main() {
  testWidgets('holding send sends one-time text on release', (tester) async {
    final draft = TextEditingController(text: 'Secret');
    final focus = FocusNode();
    final voice = VoiceComposer(_UnusedHub(), 'peer');
    var regularSends = 0;
    var oneTimeSends = 0;

    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: ContactComposer(
            draft: draft,
            focus: focus,
            voice: voice,
            editing: false,
            onChanged: (_) {},
            onSend: () => regularSends++,
            onSendOneTime: () => oneTimeSends++,
            onVoiceError: (_) {},
            onVoiceShort: () {},
          ),
        ),
      ),
    );

    final button = find.byKey(const ValueKey('contact-send'));
    final gesture = await tester.startGesture(tester.getCenter(button));
    await tester.pump(const Duration(milliseconds: 800));
    expect(find.byIcon(Icons.timer_10_rounded), findsOneWidget);
    await gesture.up();
    await tester.pumpAndSettle();

    expect(oneTimeSends, 1);
    expect(regularSends, 0);

    await voice.close();
    draft.dispose();
    focus.dispose();
  });

  testWidgets('send options expose one-time sending on a phone width', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(320, 720));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final draft = TextEditingController(text: 'Hello');
    final focus = FocusNode();
    final voice = VoiceComposer(_UnusedHub(), 'peer');
    var regularSends = 0;
    var oneTimeSends = 0;

    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: ContactComposer(
            draft: draft,
            focus: focus,
            voice: voice,
            editing: false,
            onChanged: (_) {},
            onSend: () => regularSends++,
            onSendOneTime: () => oneTimeSends++,
            onVoiceError: (_) {},
            onVoiceShort: () {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.byTooltip('Other send options'), findsOneWidget);
    expect(
      tester.getSize(find.byKey(const ValueKey('contact-send-options'))),
      const Size(48, 48),
    );

    await tester.tap(find.byKey(const ValueKey('contact-send')));
    await tester.pumpAndSettle();

    expect(regularSends, 1);
    expect(oneTimeSends, 0);

    await tester.tap(find.byKey(const ValueKey('contact-send-options')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('contact-send-once')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('contact-send-once')));
    await tester.pumpAndSettle();
    expect(regularSends, 1);
    expect(oneTimeSends, 1);

    await voice.close();
    draft.dispose();
    focus.dispose();
  });
}

class _UnusedHub implements MessengerHub {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
