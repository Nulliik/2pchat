import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:twopchat_preview/messenger/messenger_hub.dart';
import 'package:twopchat_preview/profile/preview_profile.dart';
import 'package:twopchat_preview/stickers/sticker_animation.dart';

/// A phone video made into a sticker, on a device. The video comes from the
/// computer that runs the test, as `adb reverse` serves it.
const _video = String.fromEnvironment('STICKER_VIDEO_URL');

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('a long, large video becomes a sticker in reasonable time', (
    _,
  ) async {
    final directory = await Directory.systemTemp.createTemp('2pchat-sticker-');
    final hub = await MessengerHub.open(const PreviewProfile());
    addTearDown(() async {
      await hub.close();
      await directory.delete(recursive: true);
    });
    final file = File('${directory.path}/clip.mp4');
    final request = await HttpClient().getUrl(Uri.parse(_video));
    final response = await request.close();
    await response.pipe(file.openWrite());
    final clock = Stopwatch()..start();
    final sticker = await animateVideo(hub.engine, file.path);
    debugPrint(
      'STICKER ${sticker.length} bytes in ${clock.elapsedMilliseconds} ms',
    );
    final key = await hub.createStickerPack('Video');
    await hub.stickers.addWebP(key, sticker, '🎬');
    expect(hub.stickers.pack(key)!.stickers, hasLength(1));
    expect(clock.elapsed, lessThan(const Duration(seconds: 20)));
  }, skip: !Platform.isAndroid || _video.isEmpty);
}
