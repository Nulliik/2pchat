import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:twopchat_preview/engine/engine_service.dart';
import 'package:twopchat_preview/l10n/app_localizations.dart';
import 'package:twopchat_preview/media/media_controller.dart';
import 'package:twopchat_preview/media/speech_packs_page.dart';
import 'package:twopchat_preview/media/voice.dart';
import 'package:twopchat_preview/messenger/settings_page.dart';

class _Engine extends Fake implements EngineService {
  late final download = Completer<void>();
  int requestsMade = 0;

  @override
  Future<int> speechPackProgress(String name) async => 5 << 20;

  @override
  Future<void> cancelSpeechPack(String name) async {
    expect(name, 'fr-de');
    download.completeError(const EngineFailure('speech_canceled'));
  }

  bool installed = false;

  @override
  Future<void> downloadSpeechPack(
    String name,
    String path, {
    required bool tor,
  }) async {
    expect((name, path, tor), ('fr-de', '/speech', true));
    requestsMade++;
    await download.future;
    installed = true;
  }
}

void main() {
  late _Engine engine;
  late VoicePlayback playback;
  final messenger =
      TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
  setUp(() {
    engine = _Engine();
    playback = VoicePlayback(engine, hideAddress: () => true);
    messenger.setMockMethodCallHandler(mediaChannel, (call) async {
      if (call.method == 'speechDelete') {
        expect(call.arguments, {'name': 'fr-de'});
        engine.installed = false;
        return null;
      }
      expect(call.method, 'speechPacks');
      expect(call.arguments, {'locale': 'ru'});
      return [
        {
          'name': 'en-ru-uk',
          'codes': ['en', 'ru', 'uk'],
          'languages': 'русский, английский, украинский',
          'bundled': true,
          'installed': true,
          'raw': 38 << 20,
        },
        {
          'name': 'fr-de',
          'codes': ['fr', 'de'],
          'languages': 'французский, немецкий',
          'installed': engine.installed,
          'bytes': 31 << 20,
          'raw': 36 << 20,
          'path': '/speech',
        },
      ];
    });
  });
  tearDown(() {
    messenger.setMockMethodCallHandler(mediaChannel, null);
    playback.dispose();
  });

  Future<void> mount(WidgetTester tester, {Widget? home}) async {
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('ru'),
        localizationsDelegates: const [
          AppLocalizations.delegate,
          ...GlobalMaterialLocalizations.delegates,
        ],
        supportedLocales: AppLocalizations.supportedLocales,
        home: home ?? SpeechPacksPage(playback: playback),
      ),
    );
    await tester.pump();
    await tester.pump();
  }

  final row = find.byKey(const ValueKey('pack-fr-de'));
  Future<void> tap(WidgetTester tester, Finder target) async {
    await tester.tap(target);
    await tester.pumpAndSettle();
  }

  testWidgets('settings opens the catalog and supports language codes', (
    tester,
  ) async {
    await mount(
      tester,
      home: Builder(
        builder: (context) => SettingsPage(
          notifications: null,
          background: null,
          onBack: () {},
          onSpeechPacks: () => SpeechPacksPage.open(context, playback),
        ),
      ),
    );
    await tap(tester, find.byKey(const ValueKey('settings-speech')));
    await tester.enterText(find.byType(TextField), 'DE');
    await tester.pumpAndSettle();
    expect(row, findsOneWidget);
    expect(find.byKey(const ValueKey('pack-en-ru-uk')), findsNothing);
    expect(engine.requestsMade, 0);
  });

  testWidgets(
    'bundled model is read-only and cancellation keeps shared files',
    (tester) async {
      await mount(tester);
      final bundled = find.byKey(const ValueKey('pack-en-ru-uk'));
      await tap(tester, bundled);
      expect(find.byType(AlertDialog), findsNothing);
      await tester.enterText(find.byType(TextField), 'Немецкий');
      await tester.pumpAndSettle();
      expect(bundled, findsNothing);
      await tap(tester, row);
      expect(
        find.textContaining('французский, немецкий · 31.0 MiB'),
        findsOneWidget,
      );
      await tap(tester, find.text('Отмена'));
      expect(engine.requestsMade, 0);
      await tap(tester, row);
      engine.download.complete();
      await tap(tester, find.byKey(const ValueKey('speech-download')));
      expect(engine.requestsMade, 1);
      expect(find.text('Скачано · 36.0 MiB'), findsOneWidget);
      await tap(tester, row);
      await tap(tester, find.text('Отмена'));
      expect(engine.installed, isTrue);
      await tap(tester, row);
      await tap(tester, find.byKey(const ValueKey('speech-remove')));
      expect(engine.installed, isFalse);
      expect(find.byIcon(Icons.download_rounded), findsOneWidget);
    },
  );

  testWidgets('progress and cancellation share the active chat download', (
    tester,
  ) async {
    final pending = playback.downloadPack('fr-de', '/speech');
    await mount(tester);
    await tester.pump(const Duration(milliseconds: 450));
    await tester.pump();
    expect(find.text('5.0 MiB / 31.0 MiB'), findsOneWidget);
    final canceled = expectLater(pending, throwsA(isA<EngineFailure>()));
    await tester.tap(find.byKey(const ValueKey('cancel-pack-fr-de')));
    await canceled;
    await tester.pumpAndSettle();
    expect(find.byIcon(Icons.download_rounded), findsOneWidget);
    expect(find.byType(SnackBar), findsNothing);
    expect(engine.installed, isFalse);
  });

  testWidgets(
    'reopening shows pending chat download and recovers after failure',
    (tester) async {
      final pending = playback.downloadPack('fr-de', '/speech');
      await mount(tester);
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      await tester.tap(row);
      expect(find.byType(AlertDialog), findsNothing);
      expect(engine.requestsMade, 1);
      final result = expectLater(pending, throwsA(isA<MediaFailure>()));
      engine.download.completeError(const MediaFailure());
      await result;
      await tester.pumpAndSettle();
      expect(find.byIcon(Icons.download_rounded), findsOneWidget);
      expect(find.textContaining('Не удалось скачать пакет'), findsOneWidget);
    },
  );
}
