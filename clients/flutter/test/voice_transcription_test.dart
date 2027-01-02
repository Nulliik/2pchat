import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:twopchat_preview/engine/engine_service.dart';
import 'package:twopchat_preview/l10n/app_localizations.dart';
import 'package:twopchat_preview/media/media_controller.dart';
import 'package:twopchat_preview/media/voice.dart';
import 'package:twopchat_preview/media/voice_message.dart';

class _Engine extends Fake implements EngineService {
  int opened = 0;
  final packRequests = <(String, String, bool)>[];
  var download = Completer<void>();

  @override
  Future<void> downloadSpeechPack(
    String name,
    String path, {
    required bool tor,
  }) {
    packRequests.add((name, path, tor));
    return download.future;
  }

  int progress = 0;
  final canceled = <String>[];

  @override
  Future<int> speechPackProgress(String name) async => progress;

  @override
  Future<void> cancelSpeechPack(String name) async {
    canceled.add(name);
    download.completeError(const EngineFailure('speech_canceled'));
  }

  final closed = <int>[];

  @override
  Future<int> openMedia(
    String peer,
    String meta, {
    required bool outgoing,
  }) async => ++opened;

  @override
  Future<void> closeMedia(int handle) async => closed.add(handle);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late _Engine engine;
  late VoicePlayback playback;
  setUp(() {
    engine = _Engine();
    playback = VoicePlayback(engine);
  });
  tearDown(() {
    playback.dispose();
    messenger.setMockMethodCallHandler(mediaChannel, null);
  });

  test(
    'a shared pack is downloaded once using the current privacy policy',
    () async {
      var hidden = false;
      final player = VoicePlayback(engine, hideAddress: () => hidden);
      addTearDown(player.dispose);
      hidden = true;
      final first = player.downloadPack('fr-de', '/speech');
      final second = player.downloadPack('fr-de', '/speech');
      expect(engine.packRequests, [('fr-de', '/speech', true)]);
      engine.download.complete();
      await Future.wait([first, second]);
    },
  );

  test('late recognition cannot repopulate the cache or replace a new job after lock', () async {
    final old = Completer<String>();
    final fresh = Completer<String>();
    final started = Completer<void>();
    messenger.setMockMethodCallHandler(mediaChannel, (call) async {
      if (!started.isCompleted) {
        started.complete();
        return old.future;
      }
      return fresh.future;
    });
    Future<String> run() =>
        playback.transcribe('friend', 'voice', outgoing: false);
    final pending = expectLater(run(), throwsA(isA<MediaFailure>()));
    await started.future;
    playback.clearTranscripts();
    final next = run();
    old.complete('private');
    await pending;
    expect(identical(run(), next), isTrue);
    fresh.complete('new');
    expect(await next, 'new');
    expect(engine.closed, unorderedEquals([1, 2]));
  });

  test('manual Ukrainian and automatic detection use separate jobs', () async {
    final codes = <String?>[];
    messenger.setMockMethodCallHandler(mediaChannel, (call) async {
      codes.add(call.arguments['language'] as String?);
      return 'OK';
    });
    await Future.wait([
      playback.transcribe('friend', 'voice', outgoing: false),
      playback.transcribe('friend', 'voice', outgoing: false, language: 'uk'),
    ]);
    expect(codes, [null, 'uk']);
    expect(engine.closed, unorderedEquals([1, 2]));
  });

  test(
    'concurrent requests share one sealed handle, no playback or heard event',
    () async {
      final pending = Completer<String>();
      final commands = <MethodCall>[];
      playback.onHeard = (_) => fail('unexpected receipt');
      messenger.setMockMethodCallHandler(mediaChannel, (call) async {
        commands.add(call);
        return pending.future;
      });
      final first = playback.transcribe('friend', 'voice', outgoing: false);
      final second = playback.transcribe('friend', 'voice', outgoing: false);
      expect(identical(first, second), isTrue);
      pending.complete(' Привет! ');
      expect(await first, 'Привет!');
      expect(commands.single.method, 'transcribe');
      expect(commands.single.arguments, {'handle': 1});
      expect(engine.closed, [1]);
      expect(playback.isCurrent('voice'), isFalse);
    },
  );

  test(
    'failed recognition releases the handle and the next tap can retry',
    () async {
      messenger.setMockMethodCallHandler(mediaChannel, (call) async {
        if (engine.opened == 1) throw PlatformException(code: 'asr');
        return 'Done.';
      });
      Future<String> run() =>
          playback.transcribe('group', 'recording', outgoing: true);
      await expectLater(run(), throwsA(isA<PlatformException>()));
      expect(engine.closed, [1]);
      expect(await run(), 'Done.');
      expect(engine.closed, [1, 2]);
    },
  );

  group('bubble', () {
    final button = find.byKey(const ValueKey('voice-transcribe'));
    final text = find.byKey(const ValueKey('voice-transcript'));
    final languages = <String?>[];
    var installed = false;
    String? copied;

    setUp(() {
      debugTranscribeAnywhere = true;
      languages.clear();
      installed = false;
      copied = null;
      messenger.setMockMethodCallHandler(mediaChannel, (call) async {
        switch (call.method) {
          case 'speechLanguages':
            return {'de': 'German', 'ru': 'Russian', 'be': 'Belarusian'};
          case 'speechReady':
            return ['ru'];
          case 'transcribe':
            final language = call.arguments['language'] as String?;
            languages.add(language);
            if (language == 'ru' || installed) return 'Text ${language ?? ''}';
            throw PlatformException(
              code: 'asrPack',
              details: {
                'code': 'be',
                'title': 'Belarusian',
                'name': 'be',
                'path': '/speech',
                'bytes': 36000000,
                'languages': 'Belarusian',
                'unsure': true,
              },
            );
        }
        return null;
      });
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') {
          copied = call.arguments['text'] as String;
        }
        return null;
      });
    });
    tearDown(() {
      debugTranscribeAnywhere = false;
      messenger.setMockMethodCallHandler(SystemChannels.platform, null);
    });

    Future<void> mount(WidgetTester tester, {bool shown = true}) async {
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          locale: const Locale('en'),
          home: Scaffold(
            body: shown
                ? VoiceMessage(
                    playback: playback,
                    peer: 'friend',
                    meta: 'voice',
                    outgoing: false,
                  )
                : null,
          ),
        ),
      );
      await tester.pump();
    }

    Future<void> ask(WidgetTester tester) async {
      engine.download = Completer<void>(); // in the zone of the test
      await mount(tester);
      await tester.tap(button);
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(find.textContaining('low confidence'), findsOneWidget);
    }

    testWidgets('another language can be chosen, the text can be copied and '
        'stays when the bubble is built again', (tester) async {
      await ask(tester);
      await tester.tap(find.byKey(const ValueKey('speech-other')));
      // The bubble spins behind the dialogs.
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      // What needs no download comes first.
      expect(
        tester.getTopLeft(find.text('Russian')).dy,
        lessThan(tester.getTopLeft(find.text('Belarusian')).dy),
      );
      await tester.tap(find.byKey(const ValueKey('speech-ru')));
      await tester.pumpAndSettle();
      expect(tester.widget<Text>(text).data, 'Text ru');
      await tester.tap(find.byKey(const ValueKey('voice-copy')));
      expect(copied, 'Text ru');
      await mount(tester, shown: false);
      expect(text, findsNothing);
      await mount(tester);
      expect(tester.widget<Text>(text).data, 'Text ru');
      expect(languages, [null, 'ru']);
      expect(engine.packRequests, isEmpty);
      final cached = playback.transcript('friend', 'voice', outgoing: false);
      playback.clearTranscripts();
      await tester.pumpAndSettle();
      expect(cached.text, isNull);
      expect(text, findsNothing);
      expect(find.byKey(const ValueKey('voice-copy')), findsNothing);
    });

    testWidgets('a download shows progress, survives a new bubble, tells that '
        'the network failed and goes on', (tester) async {
      await ask(tester);
      await tester.tap(find.byKey(const ValueKey('speech-download')));
      engine.progress = 9000000;
      await tester.pump(const Duration(seconds: 1));
      await tester.pump(const Duration(seconds: 1));
      expect(find.textContaining('9.0 / 36.0 MB'), findsOneWidget);
      await mount(tester, shown: false);
      await mount(tester);
      expect(find.textContaining('9.0 / 36.0 MB'), findsOneWidget);
      engine.download.completeError(const EngineFailure('speech_download'));
      await tester.pumpAndSettle();
      final failed = find.textContaining('The pack was not downloaded');
      expect(failed, findsOneWidget);
      engine.download = Completer<void>()..complete();
      installed = true;
      await tester.tap(failed);
      await tester.pumpAndSettle();
      // Neither detected nor asked again.
      expect(tester.widget<Text>(text).data, 'Text be');
      expect(languages, [null, 'be']);
      expect(engine.packRequests, hasLength(2));
    });

    testWidgets('a canceled download is not a failure', (tester) async {
      await ask(tester);
      await tester.tap(find.byKey(const ValueKey('speech-download')));
      await tester.pump(const Duration(seconds: 1));
      await tester.tap(find.byKey(const ValueKey('speech-cancel')));
      await tester.pumpAndSettle();
      expect(engine.canceled, ['be']);
      expect(find.textContaining('not downloaded'), findsNothing);
      expect(text, findsNothing);
      expect(button, findsOneWidget);
    });
  });
}
