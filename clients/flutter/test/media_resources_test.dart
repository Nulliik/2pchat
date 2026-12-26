import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:twopchat_preview/l10n/app_localizations.dart';
import 'package:twopchat_preview/media/media_controller.dart';
import 'package:twopchat_preview/media/media_image.dart';
import 'package:twopchat_preview/media/video_page.dart';
import 'package:twopchat_preview/network/route_poller.dart';
import 'package:twopchat_preview/stickers/sticker_motion.dart';

void main() {
  testWidgets('stable routes slow down and refresh immediately on change', (
    tester,
  ) async {
    var count = 0;
    var ready = true;
    final poller = RoutePoller(() async {
      count++;
      return ready;
    });
    addTearDown(poller.close);
    await poller.refresh();
    await tester.pump(const Duration(seconds: 1));
    await tester.pump(const Duration(seconds: 1));
    expect(count, 3);
    await tester.pump(const Duration(seconds: 9));
    expect(count, 3);
    await tester.pump(const Duration(seconds: 1));
    expect(count, 4);
    ready = false;
    await poller.refresh();
    expect(count, 5);
    await tester.pump(const Duration(seconds: 1));
    expect(count, 6);
    poller.close();
    await tester.pump(const Duration(minutes: 1));
    expect(count, 6);
  });

  testWidgets(
    'slow route checks never overlap and a closed route stays closed',
    (tester) async {
      final first = Completer<bool>();
      var count = 0;
      final poller = RoutePoller(() async {
        count++;
        if (count == 1) return first.future;
        throw StateError('route starting');
      });
      final run = poller.refresh();
      await poller.refresh();
      await poller.refresh();
      await tester.pump(const Duration(seconds: 20));
      expect(count, 1);
      first.complete(true);
      await run;
      await tester.pump(Duration.zero);
      expect(count, 2);
      await tester.pump(const Duration(seconds: 1));
      expect(count, 3);
      poller.close();
      await tester.pump(const Duration(seconds: 20));
      expect(count, 3);
    },
  );

  testWidgets('preview bounds track layout and screen density', (tester) async {
    final bytes = base64Decode(
      'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=',
    );
    Future<ResizeImage> render(double ratio, Size box) async {
      await tester.pumpWidget(
        MediaQuery(
          data: MediaQueryData(devicePixelRatio: ratio),
          child: Center(
            child: SizedBox.fromSize(size: box, child: MediaImage(bytes)),
          ),
        ),
      );
      return tester.widget<Image>(find.byType(Image)).image as ResizeImage;
    }

    final portrait = await render(2.5, const Size(40, 100));
    expect((portrait.width, portrait.height), (100, 250));
    expect(portrait.policy, ResizeImagePolicy.fit);
    final landscape = await render(2, const Size(160, 80));
    expect((landscape.width, landscape.height), (320, 160));
  });

  testWidgets('a hidden sticker waits for its entrance and pauses mid-flight', (
    tester,
  ) async {
    var completed = 0;
    Future<void> show(bool enabled) => tester.pumpWidget(
      MediaQuery(
        data: const MediaQueryData(),
        child: TickerMode(
          enabled: enabled,
          child: StickerMotion(
            playOnce: true,
            onPlayed: () => completed++,
            child: const SizedBox.square(dimension: 80),
          ),
        ),
      ),
    );
    await show(false);
    await tester.pump(const Duration(seconds: 2));
    expect(completed, 0);
    await show(true);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    await show(false);
    await tester.pump(const Duration(seconds: 2));
    expect(completed, 0);
    await show(true);
    await tester.pumpAndSettle();
    expect(completed, 1);
  });

  testWidgets('a state reply from before a seek cannot undo it', (
    tester,
  ) async {
    final oldState = Completer<Map<String, Object?>>();
    final messenger = tester.binding.defaultBinaryMessenger;
    var checks = 0;
    messenger.setMockMethodCallHandler(mediaChannel, (call) async {
      if (call.method == 'open') {
        return {'id': 42, 'duration': 1000, 'width': 120, 'height': 90};
      }
      if (call.method == 'state') {
        if (++checks == 1) return oldState.future;
        return {'position': 550};
      }
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(mediaChannel, null));
    final player = await MediaController.open(path: 'test', video: true);
    addTearDown(player.dispose);
    await player.play();
    await tester.pump(const Duration(milliseconds: 300));
    expect(checks, 1);
    await player.seek(const Duration(milliseconds: 500));
    oldState.complete({'position': 1000, 'ended': true});
    await tester.pump();
    expect(player.position.inMilliseconds, 500);
    expect(player.playing, isTrue);
    await tester.pump(const Duration(milliseconds: 100));
    expect(player.position.inMilliseconds, 550);
    player.dispose();
  });

  testWidgets('hiding mid-restore preserves the last playback position', (
    tester,
  ) async {
    final volume = Completer<void>();
    final closed = <int>[];
    var id = 0;
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(mediaChannel, (call) async {
      if (call.method == 'open') {
        return {'id': ++id, 'duration': 1000, 'width': 120, 'height': 90};
      }
      if (call.method == 'volume' && call.arguments['id'] == 2) {
        await volume.future;
      }
      if (call.method == 'close') closed.add(call.arguments['id'] as int);
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(mediaChannel, null));
    MediaController? current;
    final page = VideoPage(
      title: 'test',
      autoplay: false,
      open: () => MediaController.open(path: 'test', video: true),
      onPlayerChanged: (value) => current = value,
    );
    Future<void> show(bool enabled) async {
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: TickerMode(enabled: enabled, child: page),
        ),
      );
      await tester.pump();
    }

    await show(true);
    await current!.seek(const Duration(milliseconds: 600));
    await tester.tap(find.byIcon(Icons.volume_up_rounded));
    await show(false);
    await show(true);
    expect(current, isNull);
    await show(false);
    volume.complete();
    await show(true);
    final position = current!.position;
    await tester.pumpWidget(const SizedBox());
    expect(closed, [1, 2, 3]);
    expect(position.inMilliseconds, 600);
  });

  testWidgets('late play acknowledgement cannot restart polling after close', (
    tester,
  ) async {
    final playing = Completer<void>();
    final commands = <String>[];
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(mediaChannel, (call) async {
      commands.add(call.method);
      if (call.method == 'open') {
        return {'id': 42, 'duration': 1000, 'width': 120, 'height': 90};
      }
      if (call.method == 'play') await playing.future;
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(mediaChannel, null));
    final player = await MediaController.open(path: 'test', video: true);
    final run = player.play();
    await tester.pump();
    player.dispose();
    playing.complete();
    await run;
    await tester.pump(const Duration(seconds: 1));
    expect(commands, ['open', 'play', 'close']);
  });
}
