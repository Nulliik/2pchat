import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:twopchat_preview/l10n/app_localizations.dart';
import 'package:twopchat_preview/media/media_controller.dart';
import 'package:twopchat_preview/media/media_image.dart';
import 'package:twopchat_preview/media/video_page.dart';
import 'package:visibility_detector/visibility_detector.dart';

import 'sample_media.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('portrait decoding fits screen pixels and retains crop detail', (
    tester,
  ) async {
    final recorder = ui.PictureRecorder();
    ui.Canvas(recorder).drawColor(const ui.Color(0xff228844), ui.BlendMode.src);
    final picture = recorder.endRecording();
    final source = await picture.toImage(800, 1600);
    final data = await source.toByteData(format: ui.ImageByteFormat.png);
    picture.dispose();
    source.dispose();
    final bytes = data!.buffer.asUint8List();
    for (final fit in [BoxFit.contain, BoxFit.cover]) {
      await tester.pumpWidget(
        MediaQuery(
          data: const MediaQueryData(devicePixelRatio: 2),
          child: Center(
            child: SizedBox.square(
              dimension: 100,
              child: MediaImage(bytes, fit: fit),
            ),
          ),
        ),
      );
      ui.Image? decoded;
      for (int i = 0; i < 50 && decoded == null; i++) {
        await tester.pump(const Duration(milliseconds: 40));
        decoded = tester.widget<RawImage>(find.byType(RawImage)).image;
      }
      expect((
        decoded!.width,
        decoded.height,
      ), fit == BoxFit.cover ? (200, 400) : (100, 200));
    }
  });

  testWidgets('a cached GIF stops advancing outside the scroll viewport', (
    tester,
  ) async {
    final scroll = ScrollController();
    addTearDown(scroll.dispose);
    final bytes = base64Decode(sampleGif);
    var frame = -1;
    await tester.pumpWidget(
      MaterialApp(
        home: Center(
          child: SizedBox.square(
            dimension: 120,
            child: SingleChildScrollView(
              controller: scroll,
              child: Column(
                children: [
                  SizedBox.square(
                    dimension: 120,
                    child: MediaImage(
                      bytes,
                      frameBuilder: (_, child, index, _) {
                        frame = index ?? -1;
                        return child;
                      },
                    ),
                  ),
                  const SizedBox(height: 300),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    Future<void> wait() async {
      await tester.pump();
      VisibilityDetectorController.instance.notifyNow();
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 80));
      }
    }

    await wait();
    expect(frame, greaterThan(0));
    scroll.jumpTo(200);
    await wait();
    final stopped = frame;
    await wait();
    expect(frame, stopped);
    scroll.jumpTo(0);
    await wait();
    expect(frame, greaterThan(stopped));
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a hidden video releases its native player and restores paused', (
    tester,
  ) async {
    final folder = await Directory.systemTemp.createTemp('video-visibility-');
    addTearDown(() => folder.delete(recursive: true));
    final file = await File('${folder.path}/video.mp4')
        .writeAsBytes(base64Decode(sampleVideo));
    final visible = ValueNotifier(true);
    addTearDown(visible.dispose);
    MediaController? current;
    final page = VideoPage(
      title: 'video.mp4',
      open: () => MediaController.open(path: file.path, video: true),
      onPlayerChanged: (player) => current = player,
    );
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: ValueListenableBuilder(
          valueListenable: visible,
          builder: (_, value, _) => TickerMode(enabled: value, child: page),
        ),
      ),
    );
    Future<void> until(bool Function() condition) async {
      for (var i = 0; i < 100 && !condition(); i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
      expect(condition(), isTrue);
    }

    await until(() => current?.playing == true);
    final first = current!;
    await first.pause();
    await first.seek(const Duration(milliseconds: 350));
    await first.setSpeed(1.5);
    visible.value = false;
    await tester.pump();
    expect(current, isNull);
    expect(find.byType(Texture), findsNothing);
    visible.value = true;
    await until(() => current != null);
    expect(current, isNot(same(first)));
    expect(current!.playing, isFalse);
    expect(current!.position.inMilliseconds, 350);
    expect(current!.speed, 1.5);
    final beforeHide = current;
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    expect(current, isNull);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await until(() => current != null);
    expect(current, isNot(same(beforeHide)));
    expect(current!.playing, isFalse);
    await tester.pumpWidget(const SizedBox());
    expect(current, isNull);
  });
}
