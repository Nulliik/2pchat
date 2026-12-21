import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:twopchat_preview/engine/engine_service.dart';
import 'package:twopchat_preview/messenger/messenger_hub.dart';
import 'package:twopchat_preview/pictures/picture_edit.dart';
import 'package:twopchat_preview/profile/preview_profile.dart';
import 'package:twopchat_preview/stickers/builtin_stickers.dart';
import 'package:twopchat_preview/stickers/sticker_animation.dart';
import 'package:twopchat_preview/stickers/sticker_packs.dart';

import 'sample_media.dart';

Future<Uint8List> _rgba(Uint8List picture) async {
  final image = (await decodePicture(picture))!;
  return (await image.toByteData())!.buffer.asUint8List();
}

Future<Uint8List> _photo(int width, int height) async {
  final recorder = ui.PictureRecorder();
  ui.Canvas(recorder).drawRect(
    Offset.zero & Size(width.toDouble(), height.toDouble()),
    Paint()
      ..shader = const LinearGradient(
        colors: [Color(0xFF00FF00), Color(0xFF0000FF)],
      ).createShader(const Rect.fromLTWH(0, 0, 500, 500)),
  );
  final image = await recorder.endRecording().toImage(width, height);
  return (await image.toByteData(format: ui.ImageByteFormat.png))!.buffer
      .asUint8List();
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('wallpapers and stickers survive a restart and stay sealed', (
    _,
  ) async {
    final directory = await Directory.systemTemp.createTemp('2pchat-pictures-');
    final profile = _TestProfile(directory);
    var hub = await MessengerHub.open(profile);
    addTearDown(() async {
      await hub.close();
      await directory.delete(recursive: true);
    });
    final friend = base64Encode(List.filled(32, 3));
    await hub.saveContact(friend, 'Friend');

    // The system decoder reads what the engine's WebP encoder wrote.
    final encodedStickers = [
      ...builtinStickers.take(3),
      builtinStickers.firstWhere((sticker) => sticker.illustrated),
    ];
    for (final sticker in encodedStickers) {
      final png = await drawBuiltinSticker(sticker);
      final webp = await hub.engine.encodePicture(png, PictureFormat.sticker);
      final (want, got) = (await _rgba(png), await _rgba(webp));
      expect(got.length, want.length);
      var wrong = 0;
      for (var i = 0; i < want.length; i++) {
        if ((want[i] - got[i]).abs() > 2) wrong++;
      }
      expect(wrong, 0);
    }

    // Wallpaper: for this device, for both, replaced, removed.
    await hub.wallpapers.set(
      friend,
      png: await _photo(1080, 1920),
      dim: 45,
      blur: true,
      forBoth: true,
    );
    final first = hub.wallpapers.of(friend);
    final notice = (await hub.page(friend)).messages.single;
    expect((notice.notice, notice.text), (true, noticeWallpaperSet));
    expect((notice.outgoing, notice.read), (true, true));
    expect(
      (first.dim, first.blur, first.own, first.unsent),
      (45, true, false, true),
    );
    expect(await hub.wallpapers.picture(friend), isNotNull);

    // A GIF and a video become animated stickers.
    final engine = hub.engine;
    final gif = (await animatePicture(engine, base64Decode(sampleGif)))!;
    final moving = await ui.instantiateImageCodec(gif);
    expect(moving.frameCount, 6);
    for (var i = 0; i < 6; i++) {
      final frame = await moving.getNextFrame();
      expect(frame.duration.inMilliseconds, 100);
      final data = (await frame.image.toByteData())!;
      int alpha(int x, int y) =>
          data.getUint8((y * frame.image.width + x) * 4 + 3);
      expect(alpha(i * 4 + 5, 12), 255);
      expect(alpha(i * 4 + 14, 12), 0);
      if (i > 0) expect(alpha(0, 12), 0);
    }
    expect(await animatePicture(engine, await _photo(20, 20)), isNull);
    final file = File('${directory.path}/clip.mp4');
    await file.writeAsBytes(base64Decode(sampleVideo));
    final video = await ui.instantiateImageCodec(
      await animateVideo(engine, file.path),
    );
    final picture = (await video.getNextFrame()).image;
    expect((picture.width, picture.height), (64, 96));
    final data = (await picture.toByteData())!;
    (int, int, int) color(int x, int y) {
      final at = (y * 64 + x) * 4;
      return (data.getUint8(at), data.getUint8(at + 1), data.getUint8(at + 2));
    }

    expect(color(32, 5).$3, greaterThan(200));
    expect(color(32, 5).$1, lessThan(60));
    expect(color(32, 90).$1, greaterThan(200));
    expect(color(32, 90).$3, lessThan(60));
    // Decoders pad the picture to whole blocks; the padding is not shown.
    await file.writeAsBytes(base64Decode(narrowVideo));
    final narrow = (await (await ui.instantiateImageCodec(
      await animateVideo(engine, file.path),
    )).getNextFrame()).image;
    expect((narrow.width, narrow.height), (40, 24));
    final pixels = (await narrow.toByteData())!;
    for (var y = 0; y < 24; y++) {
      for (final x in [0, 20, 39]) {
        final at = (y * 40 + x) * 4;
        expect(pixels.getUint8(at + 1), greaterThan(150), reason: '$x,$y');
        expect(pixels.getUint8(at), lessThan(60), reason: '$x,$y');
        expect(pixels.getUint8(at + 2), lessThan(60), reason: '$x,$y');
      }
    }
    await file.writeAsString('not a video');
    await expectLater(
      animateVideo(engine, file.path),
      throwsA(isA<EngineFailure>()),
    );
    await file.delete();

    final key = await hub.createStickerPack('Cats');
    await hub.stickers.addPicture(key, (side) => _photo(side, side), '😀');
    await hub.stickers.addPicture(key, (side) => _photo(side, 100), '😎');
    var pack = hub.stickers.pack(key)!;
    expect(pack.stickers, hasLength(2));
    await hub.stickers.addWebP(key, gif, '🏃');
    await hub.stickers.removeSticker(
      key,
      hub.stickers.pack(key)!.stickers.last,
    );
    await hub.stickers.moveSticker(key, pack.stickers.first, 1);
    await hub.stickers.setEmoji(key, pack.stickers.first, '🐱');
    await hub.stickers.replace(
      key,
      pack.stickers.first,
      (side) => _photo(side, side),
    );
    final changed = hub.stickers.pack(key)!.stickers;
    expect(changed.map((s) => s.emoji), ['😎', '🐱']);
    expect(changed.last.id, pack.stickers.first.id);
    await expectLater(
      hub.engine.readSticker(
        hub.fingerprint,
        pack.stickers.first.meta,
        outgoing: true,
      ),
      throwsA(isA<EngineFailure>()),
    );
    pack = hub.stickers.pack(key)!;
    expect(await hub.stickers.picture(pack.stickers.first), isNotNull);

    // Sending binds the pack to the contact: only it may ask for the rest.
    expect(hub.stickers.sharedPack(friend, pack.id), isNull);
    await hub.sendSticker(friend, pack, pack.stickers.first);
    await hub.sendBuiltinSticker(friend, builtinStickers.first);
    final animal = builtinStickers.firstWhere((sticker) => sticker.illustrated);
    await hub.sendBuiltinSticker(friend, animal);
    await hub.sendPicture(
      friend,
      await _photo(300, 200),
      'a.jpg',
      caption: 'look',
    );
    expect(hub.stickers.sharedPack(friend, pack.id)?.key, key);
    final other = base64Encode(List.filled(32, 4));
    expect(hub.stickers.sharedPack(other, pack.id), isNull);
    final messages = (await hub.page(friend)).messages;
    expect(messages[0].file!.name, 'a.jpg');
    expect((messages[0].text, messages[0].file!.label), ('look', 'look'));
    expect(messages[3].file!.label, '😎');
    expect(
      messages[1].file!.name,
      '2psticker_funny_animals--${animal.id}.webp',
    );
    expect(messages[1].file!.label, animal.emoji);
    expect(messages[2].file!.name, '2psticker_moods--love.webp');
    expect(stickerPackId(messages[3].file!.name), pack.id);
    for (final message in messages) {
      if (message.notice) continue;
      expect(
        await hub.sticker(friend, message) != null,
        isSticker(message.file!.name, message.file!.size),
      );
    }

    // A pack leaves as a file and comes back as a pack.
    final meta = await hub.stickers.export(pack, 'a' * 32);
    final archive = '${directory.path}/cats.2psticker';
    await hub.engine.exportFile(friend, meta, archive, outgoing: true);
    expect(await hub.stickers.installFile(archive), 'Cats');
    expect(hub.stickers.packs, hasLength(2));
    expect(hub.stickers.packs.last.stickers.map((s) => s.emoji), ['😎', '🐱']);
    await hub.stickers.move(hub.stickers.packs.last.key, -1);
    final order = hub.stickers.packs.map((p) => p.key).toList();
    expect(order.last, key);
    await File(archive).writeAsBytes([1, 2, 3]);
    await expectLater(
      hub.stickers.installFile(archive),
      throwsA(isA<EngineFailure>()),
    );
    await File(archive).delete();

    await hub.close();
    for (final entry in directory.listSync(recursive: true)) {
      if (entry is! File) continue;
      final text = latin1.decode(await entry.readAsBytes());
      for (final clear in ['WEBPVP8L', 'JFIF', 'Cats', 'file_key']) {
        expect(
          text.contains(clear),
          isFalse,
          reason: '$clear in ${entry.path}',
        );
      }
    }
    hub = await MessengerHub.open(profile);
    final again = hub.wallpapers.of(friend);
    expect((again.meta, again.dim, again.unsent), (first.meta, 45, true));
    expect(await hub.wallpapers.picture(friend), isNotNull);
    expect(hub.stickers.packs.map((p) => p.key), order);
    expect(
      await hub.stickers.picture(hub.stickers.packs.last.stickers.last),
      isNotNull,
    );

    // One chosen for this device only is not replaced by the contact's.
    await hub.wallpapers.set(friend, dim: 10, blur: false, forBoth: false);
    final received = await hub.engine.prepareData(
      await hub.engine.encodePicture(await _photo(20, 20), PictureFormat.photo),
      'wallpaper',
      'b' * 32,
    );
    await hub.wallpapers.receive(friend, meta: received, dim: 5, blur: false);
    expect(hub.wallpapers.of(friend).meta, first.meta);
    await expectLater(
      hub.engine.readFile(friend, received, outgoing: true),
      throwsA(isA<EngineFailure>()),
    );

    await hub.removeContact(friend);
    expect(hub.wallpapers.of(friend).meta, isEmpty);
    await expectLater(
      hub.engine.readFile(friend, first.meta, outgoing: true),
      throwsA(isA<EngineFailure>()),
    );
    expect(hub.stickers.sharedPack(friend, pack.id), isNull);
    for (final pack in [...hub.stickers.packs]) {
      await hub.stickers.remove(pack.key);
    }
    expect(Directory('${directory.path}/sticker-packs').listSync(), isEmpty);
  }, skip: !Platform.isWindows);
}

class _TestProfile extends PreviewProfile {
  const _TestProfile(this.folder);

  final Directory folder;

  @override
  Future<Directory> directory() async => folder;
}
