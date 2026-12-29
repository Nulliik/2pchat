import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:twopchat_preview/engine/engine_service.dart';
import 'package:twopchat_preview/media/media_controller.dart';
import 'package:twopchat_preview/media/voice.dart';

class _Engine extends Fake implements EngineService {
  int opened = 0;
  final packRequests = <(String, String, bool)>[];
  final download = Completer<void>();

  @override
  Future<void> downloadSpeechPack(
    String name,
    String path, {
    required bool tor,
  }) {
    packRequests.add((name, path, tor));
    return download.future;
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
}
