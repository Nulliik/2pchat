import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:twopchat_preview/engine/engine_service.dart';
import 'package:twopchat_preview/l10n/app_localizations.dart';
import 'package:twopchat_preview/media/media_controller.dart';
import 'package:twopchat_preview/media/voice.dart';
import 'package:twopchat_preview/media/voice_composer.dart';
import 'package:twopchat_preview/messenger/contact_composer.dart';
import 'package:twopchat_preview/messenger/messenger_hub.dart';

void main() {
  const send = ValueKey('contact-send');
  const once = ValueKey('contact-send-once');
  late TextEditingController draft;
  late FocusNode focus;
  late VoiceComposer voice;
  late int regularSends;
  late int oneTimeSends;

  Future<void> pump(
    WidgetTester tester, {
    bool oneTime = true,
    String text = 'Secret',
  }) async {
    tester.view
      ..physicalSize = const Size(320, 720)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    draft = TextEditingController(text: text);
    focus = FocusNode();
    voice = VoiceComposer(_UnusedHub(), 'peer');
    regularSends = oneTimeSends = 0;
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: Align(
            alignment: Alignment.bottomCenter,
            child: ContactComposer(
              draft: draft,
              focus: focus,
              voice: voice,
              editing: false,
              onChanged: (_) {},
              onSend: () => regularSends++,
              onSendOneTime: oneTime ? () => oneTimeSends++ : null,
              onVoiceError: (_) {},
              onVoiceShort: () {},
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> close() async {
    await voice.close();
    draft.dispose();
    focus.dispose();
  }

  testWidgets('a tap sends at once and there is no options button', (
    tester,
  ) async {
    await pump(tester);
    expect(find.byIcon(Icons.more_horiz_rounded), findsNothing);
    expect(tester.getSize(find.byKey(send)), const Size(48, 48));
    await tester.tap(find.byKey(send));
    await tester.pumpAndSettle();
    expect((regularSends, oneTimeSends), (1, 0));
    expect(find.byKey(once), findsNothing);
    await close();
  });

  testWidgets('holding opens the options above and sends nothing itself', (
    tester,
  ) async {
    await pump(tester);
    focus.requestFocus();
    await tester.pump();
    await tester.longPress(find.byKey(send));
    await tester.pumpAndSettle();
    expect((regularSends, oneTimeSends), (0, 0));
    // A phone keeps its keyboard open.
    expect(focus.hasFocus, isTrue);
    final item = tester.getRect(find.byKey(once));
    expect(
      item.bottom,
      lessThanOrEqualTo(tester.getTopLeft(find.byKey(send)).dy),
    );
    expect(item.left, greaterThanOrEqualTo(8));
    expect(item.right, tester.getRect(find.byKey(send)).right);
    await tester.tap(find.byKey(once));
    await tester.pumpAndSettle();
    expect((regularSends, oneTimeSends), (0, 1));
    expect(find.byKey(once), findsNothing);
    await close();
  });

  testWidgets('sliding to an option and lifting the finger chooses it', (
    tester,
  ) async {
    await pump(tester);
    final finger = await tester.startGesture(
      tester.getCenter(find.byKey(send)),
    );
    await tester.pump(const Duration(milliseconds: 800));
    await tester.pumpAndSettle();
    await finger.moveTo(tester.getCenter(find.byKey(once)));
    await tester.pump();
    expect(oneTimeSends, 0);
    await finger.up();
    await tester.pumpAndSettle();
    expect((regularSends, oneTimeSends), (0, 1));
    expect(find.byKey(once), findsNothing);
    await close();
  });

  testWidgets('sliding off an option does not choose it', (tester) async {
    await pump(tester);
    final finger = await tester.startGesture(
      tester.getCenter(find.byKey(send)),
    );
    await tester.pump(const Duration(milliseconds: 800));
    await tester.pumpAndSettle();
    await finger.moveTo(tester.getCenter(find.byKey(once)));
    await tester.pump();
    await finger.moveTo(const Offset(20, 20));
    await tester.pump();
    await finger.up();
    await tester.pumpAndSettle();
    expect((regularSends, oneTimeSends), (0, 0));
    await close();
  });

  testWidgets('a right click opens the options and keeps the draft focused', (
    tester,
  ) async {
    await pump(tester);
    focus.requestFocus();
    await tester.pump();
    await tester.tap(
      find.byKey(send),
      buttons: kSecondaryButton,
      kind: PointerDeviceKind.mouse,
    );
    await tester.pumpAndSettle();
    expect(find.byKey(once), findsOneWidget);
    expect(focus.hasFocus, isTrue);
    await tester.tapAt(const Offset(20, 20));
    await tester.pumpAndSettle();
    expect(find.byKey(once), findsNothing);
    expect((regularSends, oneTimeSends), (0, 0));
    await close();
  });

  testWidgets('the keyboard sends and opens the options', (tester) async {
    await pump(tester);
    final node = Focus.of(tester.element(find.byKey(send)));
    node.requestFocus();
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect((regularSends, oneTimeSends), (1, 0));
    await tester.sendKeyEvent(LogicalKeyboardKey.contextMenu);
    await tester.pumpAndSettle();
    expect(find.byKey(once), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.byKey(once), findsNothing);
    expect(node.hasFocus, isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.contextMenu);
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect((regularSends, oneTimeSends), (1, 1));
    await close();
  });

  testWidgets('without other ways to send, holding opens nothing', (
    tester,
  ) async {
    await pump(tester, oneTime: false);
    await tester.longPress(find.byKey(send));
    await tester.pumpAndSettle();
    expect(find.byKey(once), findsNothing);
    expect(oneTimeSends, 0);
    await close();
  });

  group('a voice message', () {
    const button = ValueKey('voice-button');
    late List<String> calls;

    setUp(() {
      calls = [];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(mediaChannel, (call) async {
            calls.add(call.method);
            return switch (call.method) {
              'microphone' => true,
              // Too short to be sealed, so that no engine is needed.
              'recordState' => {'millis': 300, 'level': 10},
              _ => null,
            };
          });
    });
    tearDown(
      () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(mediaChannel, null),
    );

    testWidgets('ends when the finger holding the button is lifted', (
      tester,
    ) async {
      await pump(tester, text: '');
      final finger = await tester.startGesture(
        tester.getCenter(find.byKey(button)),
      );
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump(const Duration(milliseconds: 200));
      expect(voice.phase, VoicePhase.held);
      expect(find.byKey(button), findsOneWidget);
      await finger.up();
      await tester.pump();
      await tester.pump();
      expect(voice.phase, VoicePhase.idle);
      expect(calls, contains('recordCancel'));
      await close();
    });

    testWidgets('goes on after sliding up, with a button that sends it', (
      tester,
    ) async {
      await pump(tester, text: '');
      final finger = await tester.startGesture(
        tester.getCenter(find.byKey(button)),
      );
      await tester.pump(const Duration(milliseconds: 300));
      await finger.moveBy(const Offset(0, -90));
      await tester.pump();
      await finger.up();
      await tester.pump(const Duration(milliseconds: 200));
      expect(voice.phase, VoicePhase.locked);
      expect(
        find.descendant(
          of: find.byKey(button),
          matching: find.byIcon(Icons.arrow_upward_rounded),
        ),
        findsOneWidget,
      );
      await tester.tap(find.byKey(button));
      await tester.pump();
      await tester.pump();
      expect(voice.phase, VoicePhase.idle);
      await close();
    });

    testWidgets('is cancelled by sliding aside', (tester) async {
      await pump(tester, text: '');
      final finger = await tester.startGesture(
        tester.getCenter(find.byKey(button)),
      );
      await tester.pump(const Duration(milliseconds: 300));
      await finger.moveBy(const Offset(-120, 0));
      await tester.pump();
      expect(voice.phase, VoicePhase.idle);
      expect(calls, contains('recordCancel'));
      await finger.up();
      await tester.pump();
      await close();
    });
  });
}

class _UnusedHub implements MessengerHub {
  @override
  final engine = _UnusedEngine();

  @override
  late final voice = VoicePlayback(engine);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _UnusedEngine implements EngineService {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
