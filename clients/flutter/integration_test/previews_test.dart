import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:twopchat_preview/messenger/messenger_hub.dart';
import 'package:twopchat_preview/profile/preview_profile.dart';

import 'sample_media.dart';

Future<Uint8List> _photo(int width, int height) async {
  final recorder = ui.PictureRecorder();
  ui.Canvas(recorder).drawRect(
    Offset.zero & Size(width.toDouble(), height.toDouble()),
    Paint()..color = const Color(0xFFFF0000),
  );
  final image = await recorder.endRecording().toImage(width, height);
  return (await image.toByteData(format: ui.ImageByteFormat.png))!.buffer
      .asUint8List();
}

Future<ui.Image> _decode(Uint8List bytes) async =>
    (await (await ui.instantiateImageCodec(bytes)).getNextFrame()).image;

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('pictures and videos that are sent get a small preview', (
    _,
  ) async {
    final directory = await Directory.systemTemp.createTemp('2pchat-preview-');
    final hub = await MessengerHub.open(_TestProfile(directory));
    addTearDown(() async {
      await hub.close();
      await directory.delete(recursive: true);
    });
    final friend = base64Encode(List.filled(32, 3));
    await hub.saveContact(friend, 'Friend');
    Future<Uint8List?> send(String name, List<int> bytes) async {
      final file = File('${directory.path}/$name');
      await file.writeAsBytes(bytes);
      await hub.sendFile(friend, file.path, name);
      final sent = (await hub.page(friend)).messages.first.file!;
      expect(sent.name, name);
      return hub.previews.of(friend, sent.meta, outgoing: true);
    }

    // A picture is made smaller; JPEG, so a receiver decodes no other format.
    final photo = (await send('photo.png', await _photo(1200, 800)))!;
    expect(photo.sublist(0, 3), [0xff, 0xd8, 0xff]);
    expect(photo.length, lessThanOrEqualTo(12 * 1024));
    final picture = await _decode(photo);
    expect((picture.width, picture.height), (320, 213));
    final pixels = (await picture.toByteData())!;
    expect(pixels.getUint8(0), greaterThan(200));
    expect(pixels.getUint8(2), lessThan(60));

    // A video gives its first frame, upright.
    final video = await _decode(
      (await send('clip.mp4', base64Decode(sampleVideo)))!,
    );
    expect((video.width, video.height), (64, 96));
    final frame = (await video.toByteData())!;
    expect(frame.getUint8((5 * 64 + 32) * 4 + 2), greaterThan(200));

    // Other files have none.
    expect(await send('notes.bin', [1, 2, 3]), isNull);
    expect(await send('broken.jpg', [1, 2, 3]), isNull);
  }, skip: !Platform.isWindows);
}

class _TestProfile extends PreviewProfile {
  const _TestProfile(this.folder);

  final Directory folder;

  @override
  Future<Directory> directory() async => folder;
}
