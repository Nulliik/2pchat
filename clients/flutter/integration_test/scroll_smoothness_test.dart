import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/scheduler.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:twopchat_preview/chat/conversation_preferences.dart';
import 'package:twopchat_preview/groups/group_page.dart';
import 'package:twopchat_preview/l10n/app_localizations.dart';
import 'package:twopchat_preview/messenger/contact_chat_page.dart';
import 'package:twopchat_preview/messenger/messenger_hub.dart';
import 'package:twopchat_preview/profile/preview_profile.dart';

/// Scrolls long conversations with pictures and tells how the frames went.
/// It fails only on errors; the numbers are to compare one build with another.
void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('long conversations scroll', (tester) async {
    final directory = await Directory.systemTemp.createTemp('2pchat-smooth-');
    final hub = await MessengerHub.open(_TestProfile(directory));
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      await hub.close();
      await directory.delete(recursive: true).catchError((_) => directory);
    });
    final friend = base64Encode(List.filled(32, 9));
    await hub.saveContact(friend, 'Friend');
    final group = await hub.groups.create(
      'Many',
      name: 'Me',
      tor: false,
      people: const [],
    );
    final pictures = [
      for (var i = 0; i < 4; i++) (await tester.runAsync(() => _picture(i)))!,
    ];
    // As a phone's camera makes them: several megabytes each.
    final large = (await tester.runAsync(_noise))!;
    await tester.runAsync(() async {
      for (var i = 0; i < 300; i++) {
        if (i % 50 == 25) {
          await hub.groups.sendFiles(group, [
            {'data': base64Encode(large), 'name': 'camera$i.png'},
          ]);
        }
        if (i % 10 == 5) {
          await hub.sendPicture(friend, pictures[i % 4], 'p$i.png');
          await hub.groups.sendFiles(group, [
            {'data': base64Encode(pictures[i % 4]), 'name': 'p$i.png'},
          ]);
        } else {
          final text = 'Message $i ${'and some words ' * (i % 7)}';
          await hub.store.enqueue(friend, text);
          await hub.groups.run(group, 'text', {'text': text});
        }
      }
    });

    final preferences = ConversationPreferences(null);
    Future<void> measure(String name, Widget page) async {
      // How long the thread that draws was kept from anything else.
      final stalls = <int>[];
      final clock = Stopwatch()..start();
      var last = 0;
      final tick = Timer.periodic(const Duration(milliseconds: 2), (_) {
        final now = clock.elapsedMilliseconds;
        if (now - last > 32) stalls.add(now - last);
        last = now;
      });
      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('en'),
          supportedLocales: AppLocalizations.supportedLocales,
          localizationsDelegates: const [
            AppLocalizations.delegate,
            ...GlobalMaterialLocalizations.delegates,
          ],
          home: page,
        ),
      );
      for (var i = 0; i < 20; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 100)),
        );
        await tester.pump();
      }
      final list = find.byKey(const ValueKey('contact-history'));
      expect(list, findsOneWidget);
      final timings = <ui.FrameTiming>[];
      void collect(List<ui.FrameTiming> more) => timings.addAll(more);
      SchedulerBinding.instance.addTimingsCallback(collect);
      final watch = Stopwatch()..start();
      // Up towards the older ones, then back down, as a thumb would.
      for (final up in [true, true, true, true, false, false, false, false]) {
        await tester.fling(list, Offset(0, up ? 600 : -600), 2500);
        for (var i = 0; i < 40; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 16)),
          );
          await tester.pump(const Duration(milliseconds: 16));
        }
      }
      watch.stop();
      tick.cancel();
      await tester.pumpAndSettle();
      SchedulerBinding.instance.removeTimingsCallback(collect);
      final build = [
        for (final t in timings) t.buildDuration.inMicroseconds / 1000,
      ]..sort();
      final raster = [
        for (final t in timings) t.rasterDuration.inMicroseconds / 1000,
      ]..sort();
      double at(List<double> sorted, double share) =>
          sorted.isEmpty ? 0 : sorted[((sorted.length - 1) * share).round()];
      final report = {
        'frames': timings.length,
        'buildMedian': at(build, .5),
        'build90': at(build, .9),
        'buildWorst': at(build, 1),
        'rasterMedian': at(raster, .5),
        'raster90': at(raster, .9),
        'rasterWorst': at(raster, 1),
        'stalls': stalls.length,
        'worstStall': stalls.fold(0, (a, b) => a > b ? a : b),
      };
      binding.reportData = {...?binding.reportData, name: report};
      // ignore: avoid_print
      print('SMOOTHNESS $name ${jsonEncode(report)}');
      expect(tester.takeException(), isNull);
    }

    await measure(
      'contact',
      ContactChatPage(hub: hub, peer: friend, preferences: preferences),
    );
    await measure(
      'group',
      GroupPage(
        hub: hub,
        group: group,
        preferences: preferences,
        onGone: () {},
        onOpenPeer: (_, _) {},
        onOpenGroup: (_) {},
      ),
    );
  }, skip: !Platform.isWindows && !Platform.isAndroid);
}

/// A photo-like picture, different for each [seed].
Future<Uint8List> _picture(int seed) async {
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder);
  const width = 1200.0, height = 900.0;
  for (var y = 0; y < 30; y++) {
    canvas.drawRect(
      Rect.fromLTWH(0, y * height / 30, width, height / 30),
      Paint()
        ..color = HSVColor.fromAHSV(
          1,
          (seed * 70 + y * 9) % 360,
          .5,
          .8,
        ).toColor(),
    );
  }
  canvas.drawCircle(
    Offset(width / 2, height / 2),
    200 + seed * 40,
    Paint()..color = Colors.white70,
  );
  final image = await recorder.endRecording().toImage(
    width.toInt() - seed * 200,
    height.toInt(),
  );
  final data = await image.toByteData(format: ui.ImageByteFormat.png);
  image.dispose();
  return data!.buffer.asUint8List();
}

/// A picture that does not compress, of about six megabytes.
Future<Uint8List> _noise() async {
  const width = 1500, height = 1000;
  final pixels = Uint8List(width * height * 4);
  var seed = 7;
  for (var i = 0; i < pixels.length; i++) {
    seed = (seed * 1103515245 + 12345) & 0x7fffffff;
    pixels[i] = i % 4 == 3 ? 255 : seed >> 16;
  }
  final buffer = await ui.ImmutableBuffer.fromUint8List(pixels);
  final descriptor = ui.ImageDescriptor.raw(
    buffer,
    width: width,
    height: height,
    pixelFormat: ui.PixelFormat.rgba8888,
  );
  final codec = await descriptor.instantiateCodec();
  final image = (await codec.getNextFrame()).image;
  final data = await image.toByteData(format: ui.ImageByteFormat.png);
  image.dispose();
  return data!.buffer.asUint8List();
}

class _TestProfile extends PreviewProfile {
  const _TestProfile(this.folder);

  final Directory folder;

  @override
  Future<Directory> directory() async => folder;
}
