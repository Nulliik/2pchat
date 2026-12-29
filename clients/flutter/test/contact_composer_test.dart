import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:twopchat_preview/engine/engine_service.dart';
import 'package:twopchat_preview/l10n/app_localizations.dart';
import 'package:twopchat_preview/media/dictation_bar.dart';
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

  group('dictation', () {
    const button = ValueKey('voice-button');
    late List<MethodCall> calls;
    late String heard;
    PlatformException? failure;
    Completer<String>? ending;

    setUp(() {
      calls = [];
      heard = '';
      failure = null;
      ending = null;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(mediaChannel, (call) async {
            calls.add(call);
            switch (call.method) {
              case 'microphone':
                return true;
              case 'speechLanguages':
                return {'ru': 'русский', 'en': 'английский', 'de': 'немецкий'};
              case 'recordState':
                return {'millis': 1500, 'level': 10, 'text': heard};
              case 'dictate':
                if (failure case final error?) throw error;
                return null;
              case 'dictateStop':
                return ending?.future ?? heard;
              default:
                return null;
            }
          });
    });
    tearDown(
      () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(mediaChannel, null),
    );

    List<String> names() => [
      for (final call in calls)
        if (call.method != 'recordState') call.method,
    ];

    Future<void> settle(WidgetTester tester) async {
      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
    }

    Future<void> begin(WidgetTester tester) async {
      await pump(tester, text: '');
      await tester.tap(find.byKey(button));
      await settle(tester);
      expect(voice.phase, VoicePhase.locked);
      await tester.tap(find.byKey(const ValueKey('voice-dictate')));
      await settle(tester);
      expect(voice.phase, VoicePhase.dictating);
    }

    testWidgets('writes into the field and sends the finished text', (
      tester,
    ) async {
      await begin(tester);
      heard = 'Привет, как';
      await settle(tester);
      expect(draft.text, 'Привет, как');
      expect(regularSends, 0);
      ending = Completer();
      await tester.tap(find.byKey(button));
      await tester.pump();
      expect(voice.phase, VoicePhase.settling);
      expect(regularSends, 0);
      ending!.complete('Привет, как дела?');
      await settle(tester);
      expect(draft.text, 'Привет, как дела?');
      expect(regularSends, 1);
      expect(voice.phase, VoicePhase.idle);
      expect(names(), isNot(contains('recordStop')));
      await close();
    });

    testWidgets('begins by sliding the held button aside and up', (
      tester,
    ) async {
      await pump(tester, text: '');
      final finger = await tester.startGesture(
        tester.getCenter(find.byKey(button)),
      );
      await tester.pump(const Duration(milliseconds: 300));
      final target = find.byKey(const ValueKey('voice-dictate-target'));
      expect(target, findsOneWidget);
      await finger.moveTo(tester.getCenter(target));
      // Lifted before the languages are known: nothing may be sent.
      await finger.up();
      await settle(tester);
      expect(voice.phase, VoicePhase.dictating);
      expect(names(), containsAllInOrder(['recordStart', 'dictate']));
      expect(names(), isNot(contains('recordCancel')));
      heard = 'Да';
      await settle(tester);
      await tester.tap(find.byKey(const ValueKey('dictation-done')));
      await settle(tester);
      expect((draft.text, regularSends), ('Да', 0));
      expect(find.byKey(send), findsOneWidget);
      await close();
    });

    testWidgets('keeps the newest words of a long text in view', (
      tester,
    ) async {
      await begin(tester);
      heard = 'слово ' * 80;
      await settle(tester);
      final scroll = tester
          .widget<TextField>(find.byKey(const ValueKey('contact-draft')))
          .scrollController!
          .position;
      expect(scroll.maxScrollExtent, greaterThan(0));
      expect(scroll.pixels, scroll.maxScrollExtent);
      await close();
    });

    testWidgets('touching the text ends it, so that it can be edited', (
      tester,
    ) async {
      await begin(tester);
      heard = 'Встреча в пять';
      await settle(tester);
      await tester.tap(find.byKey(const ValueKey('contact-draft')));
      await settle(tester);
      expect(voice.phase, VoicePhase.idle);
      await tester.enterText(
        find.byKey(const ValueKey('contact-draft')),
        'Встреча в шесть',
      );
      expect(draft.text, 'Встреча в шесть');
      await close();
    });

    testWidgets('is dropped with its text', (tester) async {
      await begin(tester);
      heard = 'Не то';
      await settle(tester);
      await tester.tap(find.byKey(const ValueKey('dictation-cancel')));
      await settle(tester);
      expect((draft.text, voice.phase), ('', VoicePhase.idle));
      expect(names(), contains('recordCancel'));
      await close();
    });

    testWidgets('does not touch a field that something else has changed', (
      tester,
    ) async {
      await begin(tester);
      heard = 'Раз';
      await settle(tester);
      draft.text = 'Другое';
      heard = 'Раз два';
      await settle(tester);
      expect((draft.text, voice.phase), ('Другое', VoicePhase.idle));
      await close();
    });

    testWidgets('hears all of it again in a chosen language and remembers it', (
      tester,
    ) async {
      await begin(tester);
      expect(calls.lastWhere((it) => it.method == 'dictate').arguments, {
        'language': 'en',
      });
      await tester.tap(find.byKey(const ValueKey('dictation-language')));
      await settle(tester);
      await tester.tap(find.byKey(const ValueKey('dictation-ru')));
      await settle(tester);
      expect(calls.lastWhere((it) => it.method == 'dictate').arguments, {
        'language': 'ru',
      });
      expect(voice.hub.dictationLanguage, 'ru');
      expect(voice.phase, VoicePhase.dictating);
      expect(names().where((it) => it == 'recordStart'), hasLength(1));
      await close();
    });

    final missing = PlatformException(
      code: 'asrPack',
      details: {
        'code': 'en',
        'title': 'английский',
        'name': 'en-ru-uk',
        'path': '/speech',
        'bytes': 33000000,
        'languages': 'английский, русский, украинский',
      },
    );
    const get = ValueKey('dictation-get');
    const download = ValueKey('dictation-download');

    Future<void> beginWithout(WidgetTester tester) async {
      failure = missing;
      await pump(tester, text: '');
      await tester.tap(find.byKey(button));
      await settle(tester);
      await tester.tap(find.byKey(const ValueKey('voice-dictate')));
      await settle(tester);
      expect(voice.phase, VoicePhase.waiting);
      expect(find.byKey(download), findsOneWidget);
    }

    testWidgets('keeps what was said until its language is downloaded', (
      tester,
    ) async {
      await beginWithout(tester);
      // The microphone is off, but the sound is not dropped.
      expect(names(), contains('recordHold'));
      expect(names(), isNot(contains('recordCancel')));
      final engine = voice.hub.engine as _UnusedEngine;
      await tester.tap(find.byKey(download));
      await settle(tester);
      expect(engine.packs, ['en-ru-uk']);
      expect(voice.phase, VoicePhase.waiting);
      expect(find.text('50%'), findsOneWidget);
      failure = null;
      heard = 'Сказано раньше.';
      engine.arrived.complete();
      await settle(tester);
      expect((draft.text, voice.phase), ('Сказано раньше.', VoicePhase.idle));
      expect(regularSends, 0);
      expect(names().last, 'dictateStop');
      await close();
    });

    testWidgets('offers the download again after a refusal or a failure', (
      tester,
    ) async {
      await beginWithout(tester);
      await tester.tap(find.text('Cancel'));
      await settle(tester);
      expect(voice.phase, VoicePhase.waiting);
      await tester.tap(find.byKey(get));
      await settle(tester);
      await tester.tap(find.byKey(download));
      await settle(tester);
      (voice.hub.engine as _UnusedEngine).arrived.completeError(
        const EngineFailure('speech_download'),
      );
      await settle(tester);
      expect(voice.phase, VoicePhase.waiting);
      expect(find.byKey(get), findsOneWidget);
      expect(names(), isNot(contains('recordCancel')));
      // The notice covers the field for a while.
      await tester.pump(const Duration(seconds: 5));
      await settle(tester);
      await tester.tap(find.byKey(const ValueKey('dictation-cancel')));
      await settle(tester);
      expect(voice.phase, VoicePhase.idle);
      expect(names(), contains('recordCancel'));
      await close();
    });

    testWidgets('can use another language for what was kept', (tester) async {
      await beginWithout(tester);
      await tester.tap(find.text('Cancel'));
      await settle(tester);
      failure = null;
      heard = 'Привет';
      await tester.tap(find.byKey(const ValueKey('dictation-language')));
      await settle(tester);
      await tester.tap(find.byKey(const ValueKey('dictation-ru')));
      await settle(tester);
      expect((draft.text, voice.phase), ('Привет', VoicePhase.idle));
      await close();
    });

    testWidgets('keeps speech that ended before the model was found missing', (
      tester,
    ) async {
      await begin(tester);
      ending = Completer();
      await tester.tap(find.byKey(const ValueKey('dictation-done')));
      await tester.pump();
      ending!.completeError(missing);
      await settle(tester);
      expect(voice.phase, VoicePhase.waiting);
      expect(find.byKey(download), findsOneWidget);
      expect(names(), isNot(contains('recordCancel')));
      await close();
      expect(names(), contains('recordCancel'));
    });

    testWidgets('says so when nothing was heard', (tester) async {
      await begin(tester);
      await tester.tap(find.byKey(button));
      await settle(tester);
      expect(regularSends, 0);
      expect(find.text('No speech detected'), findsOneWidget);
      await close();
    });

    testWidgets('is not offered on Windows', (tester) async {
      await pump(tester, text: '');
      await tester.tap(find.byKey(button));
      await settle(tester);
      expect(voice.phase, VoicePhase.locked);
      expect(find.byKey(const ValueKey('voice-dictate')), findsNothing);
      await close();
    }, variant: TargetPlatformVariant.only(TargetPlatform.windows));
  });

  test('the first language of dictation follows the application', () {
    const codes = ['ru', 'en', 'uz-Latn'];
    expect(defaultSpeechLanguage(codes, const Locale('ru')), 'ru');
    expect(defaultSpeechLanguage(codes, const Locale('uz')), 'uz-Latn');
    expect(defaultSpeechLanguage(codes, const Locale('pl')), 'en');
  });
}

class _UnusedHub implements MessengerHub {
  @override
  final engine = _UnusedEngine();

  @override
  late final voice = VoicePlayback(engine);

  @override
  String? dictationLanguage;

  @override
  Future<void> setDictationLanguage(String code) async =>
      dictationLanguage = code;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _UnusedEngine implements EngineService {
  final packs = <String>[];
  final arrived = Completer<void>();

  @override
  Future<int> speechPackProgress(String name) async => 16500000;

  @override
  Future<void> downloadSpeechPack(
    String name,
    String path, {
    required bool tor,
  }) {
    packs.add(name);
    return arrived.future;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
