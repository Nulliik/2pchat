import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:twopchat_preview/pictures/outgoing_photo.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late File file;
  setUp(() async {
    final directory = await Directory.systemTemp.createTemp('photo-test-');
    file = File('${directory.path}/source');
    addTearDown(() => directory.delete(recursive: true));
  });

  test(
    'a renamed BMP sends only pixels and leaves the original intact',
    () async {
      final bytes = ByteData(58)
        ..setUint16(0, 0x424d)
        ..setUint32(2, 58, Endian.little)
        ..setUint32(10, 54, Endian.little)
        ..setUint32(14, 40, Endian.little)
        ..setUint32(18, 1, Endian.little)
        ..setUint32(22, 1, Endian.little)
        ..setUint16(26, 1, Endian.little)
        ..setUint16(28, 24, Endian.little)
        ..setUint8(56, 255);
      final raw = [...bytes.buffer.asUint8List(), ...ascii.encode('SECRETGPS')];
      await file.writeAsBytes(raw);
      final photo = (await outgoingPhoto(file.path, 'picture.bin'))!;
      expect(photo.name, 'picture.png');
      expect(latin1.decode(photo.bytes), isNot(contains('SECRETGPS')));
      expect(await file.readAsBytes(), raw);
      final codec = await ui.instantiateImageCodec(photo.bytes);
      addTearDown(codec.dispose);
      final image = (await codec.getNextFrame()).image;
      addTearDown(image.dispose);
      expect((await image.toByteData())!.buffer.asUint8List(), [
        255,
        0,
        0,
        255,
      ]);
    },
  );

  test('undecodable platform photos never fall back to the original', () async {
    for (final brand in ['heic', 'mif1', 'avif', 'avis']) {
      await file.writeAsBytes([
        0,
        0,
        0,
        24,
        ...ascii.encode('ftyp${brand}SECRETGPS'),
      ]);
      await expectLater(
        outgoingPhoto(file.path, 'picture.bin'),
        throwsFormatException,
      );
    }
  });

  test(
    'ordinary files are delegated unchanged regardless of extension',
    () async {
      await file.writeAsString('ordinary data');
      expect(await outgoingPhoto(file.path, 'report.heic'), isNull);
    },
  );
}
