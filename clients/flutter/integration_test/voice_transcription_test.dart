import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart' show PlatformException;
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:twopchat_preview/l10n/app_localizations.dart';
import 'package:twopchat_preview/lock/app_lock.dart';
import 'package:twopchat_preview/media/speech_packs_page.dart';
import 'package:twopchat_preview/media/media_controller.dart';
import 'package:twopchat_preview/media/voice.dart';
import 'package:twopchat_preview/media/voice_message.dart';
import 'package:twopchat_preview/messenger/messenger_hub.dart';
import 'package:twopchat_preview/profile/preview_profile.dart';

import 'sample_media.dart';
import 'sample_speech.dart';

class _Profile extends PreviewProfile {
  const _Profile(this.folder);
  final Directory folder;
  @override
  Future<Directory> directory() async => folder;
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  // Optionally supply a synthetic spoken AAC recording to exercise recognition.
  const speech = String.fromEnvironment('ASR_SAMPLE');
  const expected = String.fromEnvironment('ASR_WORD');
  const count = int.fromEnvironment('ASR_COUNT', defaultValue: 1);
  testWidgets('a sealed voice message expands and collapses without playing', (
    tester,
  ) async {
    final folder = await Directory.systemTemp.createTemp('voice-transcript-');
    final hub = await MessengerHub.open(_Profile(folder));
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox());
      await hub.close();
      await folder.delete(recursive: true);
    });
    final meta = await hub.engine.prepareData(
      base64Decode(speech.isEmpty ? sampleVoice : speech),
      'voice_1.m4a',
      'b' * 32,
    );
    // Opt in only on a fresh test device with a synthetic German fixture.
    if (const bool.fromEnvironment('ASR_MANAGE')) {
      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('ru'),
          localizationsDelegates: const [
            AppLocalizations.delegate,
            ...GlobalMaterialLocalizations.delegates,
          ],
          supportedLocales: AppLocalizations.supportedLocales,
          home: SpeechPacksPage(playback: hub.voice),
        ),
      );
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'de');
      await tester.pumpAndSettle();
      final row = find.byKey(const ValueKey('pack-fr-de'));
      expect(row, findsOneWidget);
      await tester.tap(row);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('speech-download')));
      final installed = find.byIcon(Icons.delete_outline_rounded);
      for (var i = 0; i < 900 && installed.evaluate().isEmpty; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(installed, findsOneWidget);
      final result = await hub.voice.transcribe(
        hub.fingerprint,
        meta,
        outgoing: true,
      );
      expect(result.toLowerCase(), contains(expected.toLowerCase()));
      await tester.tap(row);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('speech-remove')));
      await tester.pumpAndSettle();
      expect(installed, findsNothing);
      expect(find.byIcon(Icons.download_rounded), findsOneWidget);
    }
    Future<void> mount(String? name) async {
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: const [
            AppLocalizations.delegate,
            ...GlobalMaterialLocalizations.delegates,
          ],
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: Center(
              child: VoiceMessage(
                key: ValueKey(name),
                playback: hub.voice,
                peer: hub.fingerprint,
                meta: meta,
                outgoing: true,
                name: name,
              ),
            ),
          ),
        ),
      );
      await tester.pump();
    }

    final button = find.byKey(const ValueKey('voice-transcribe'));
    final transcript = find.byKey(const ValueKey('voice-transcript'));
    await mount('music.m4a');
    expect(button, findsNothing);
    await mount(null);
    expect(transcript, findsNothing);
    await tester.tap(button);
    if (const bool.fromEnvironment('ASR_DOWNLOAD')) {
      final download = find.byKey(const ValueKey('speech-download'));
      Future<void> waitForPrompt() async {
        for (var i = 0; i < 150 && download.evaluate().isEmpty; i++) {
          await tester.pump(const Duration(milliseconds: 100));
        }
        expect(download, findsOneWidget);
        await tester.pump(const Duration(milliseconds: 400));
      }

      await waitForPrompt();
      await tester.tap(
        find.text(AppLocalizations.of(tester.element(button)).cancel),
      );
      await tester.pumpAndSettle();
      expect(transcript, findsNothing);
      await tester.tap(button);
      await waitForPrompt();
      await tester.tap(download);
    }
    for (var i = 0; i < 600 && transcript.evaluate().isEmpty; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(transcript, findsOneWidget);
    final text = tester.widget<Text>(transcript).data!;
    if (speech.isEmpty) {
      expect(text, AppLocalizations.of(tester.element(button)).voiceNoSpeech);
    } else {
      expect(expected, isNotEmpty);
      expect(
        expected.toLowerCase().allMatches(text.toLowerCase()).length,
        greaterThanOrEqualTo(count),
      );
    }
    expect(hub.voice.isPlaying(meta), isFalse);
    await tester.tap(button);
    await tester.pump();
    expect(transcript, findsNothing);
    await tester.tap(button);
    await tester.pump();
    expect(tester.widget<Text>(transcript).data, text);
    await tester.longPress(button);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('speech-')), findsOneWidget);
    await tester.tap(
      find.text(AppLocalizations.of(tester.element(button)).cancel),
    );
    await tester.pumpAndSettle();
    final lock = AppLock(_Profile(folder))..onLock = hub.voice.clearTranscripts;
    addTearDown(lock.dispose);
    await lock.load();
    await lock.setCode('1234');
    final cached = hub.voice.transcript(hub.fingerprint, meta, outgoing: true);
    expect(cached.text, isNotNull);
    lock.lock();
    await tester.pump();
    expect(cached.text, isNull);
    expect(transcript, findsNothing);
    expect(await lock.unlock('1234'), UnlockResult.opened);
    await tester.pump();
    expect(transcript, findsNothing);
    if (speech.isNotEmpty) {
      final tone = await hub.engine.prepareData(
        base64Decode(sampleVoice),
        'voice_2.m4a',
        'c' * 32,
      );
      expect(
        await hub.voice.transcribe(hub.fingerprint, tone, outgoing: true),
        isEmpty,
      );
    }
  }, skip: !recognizesSpeech);

  testWidgets('speech becomes text, and a language without a model asks', (
    tester,
  ) async {
    final folder = await Directory.systemTemp.createTemp('voice-speech-');
    final hub = await MessengerHub.open(_Profile(folder));
    addTearDown(() async {
      await hub.close();
      await folder.delete(recursive: true);
    });
    final meta = await hub.engine.prepareData(
      base64Decode(sampleSpeech),
      'voice_1.m4a',
      'd' * 32,
    );
    Future<String> transcribe([String? language]) => hub.voice.transcribe(
      hub.fingerprint,
      meta,
      outgoing: true,
      language: language,
    );
    expect(await transcribe(), contains('for your country'));
    expect(await transcribe('en'), contains('for your country'));

    final languages = await mediaChannel.invokeMapMethod<String, String>(
      'speechLanguages',
    );
    final ready = await mediaChannel.invokeListMethod<String>('speechReady');
    expect(languages!.keys, containsAll(['ru', 'en', 'uk', 'de']));
    expect(ready, containsAll(['ru', 'en', 'uk']));
    if (ready!.contains('de')) return; // Downloaded on this device.
    await expectLater(
      transcribe('de'),
      throwsA(
        isA<PlatformException>()
            .having((error) => error.code, 'code', 'asrPack')
            .having((error) => (error.details as Map)['name'], 'name', 'fr-de')
            .having(
              (error) => (error.details as Map)['path'],
              'path',
              isNotEmpty,
            ),
      ),
    );
  }, skip: !recognizesSpeech);
}
