import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:twopchat_preview/messenger/messenger_hub.dart';
import 'package:twopchat_preview/profile/preview_profile.dart';

/// Gives [profile] the name and picture the app asks for before the chats.
Future<void> completeProfile(WidgetTester tester, PreviewProfile profile) =>
    tester.runAsync(() async {
      final hub = await MessengerHub.open(profile);
      try {
        final face = await facePicture();
        await hub.saveOwnProfile(
          hub.ownProfile.copyWith(name: 'Anna', avatar: () => face),
        );
      } finally {
        await hub.close();
      }
    });

/// A small picture to use as one's face.
Future<Uint8List> facePicture() async {
  final recorder = ui.PictureRecorder();
  ui.Canvas(recorder).drawCircle(
    const ui.Offset(32, 32),
    24,
    ui.Paint()..color = const ui.Color(0xff3070e0),
  );
  final image = await recorder.endRecording().toImage(64, 64);
  final data = await image.toByteData(format: ui.ImageByteFormat.png);
  image.dispose();
  return data!.buffer.asUint8List();
}
