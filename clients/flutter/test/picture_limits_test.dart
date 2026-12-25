import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:twopchat_preview/profile/picture_limits.dart';
import 'package:twopchat_preview/profile/user_profile.dart';

/// A valid 1x1 PNG whose header can claim another size.
Uint8List png(int width, int height) {
  final bytes = Uint8List.fromList([
    0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a, //
    0, 0, 0, 13, 0x49, 0x48, 0x44, 0x52, //
    0, 0, 0, 1, 0, 0, 0, 1, 8, 6, 0, 0, 0, 0x1f, 0x15, 0xc4, 0x89, //
    0, 0, 0, 13, 0x49, 0x44, 0x41, 0x54, //
    0x78, 0x9c, 0x63, 0xf8, 0xcf, 0xc0, 0xf0, 0x1f, 0, 5, 0, 1, 0xff, //
    0x89, 0x99, 0x3d, 0x1d, //
    0, 0, 0, 0, 0x49, 0x45, 0x4e, 0x44, 0xae, 0x42, 0x60, 0x82,
  ]);
  ByteData.sublistView(bytes)
    ..setUint32(16, width)
    ..setUint32(20, height);
  // The checksum must match, or the decoder refuses the header anyway.
  ByteData.sublistView(bytes).setUint32(29, _crc(bytes.sublist(12, 29)));
  return bytes;
}

int _crc(List<int> data) {
  var crc = 0xffffffff;
  for (final byte in data) {
    crc ^= byte;
    for (var i = 0; i < 8; i++) {
      crc = crc & 1 == 1 ? (crc >> 1) ^ 0xedb88320 : crc >> 1;
    }
  }
  return crc ^ 0xffffffff;
}

void main() {
  testWidgets('refuses pictures by their claimed size', (tester) async {
    await tester.runAsync(() async {
      expect(await pictureFits(png(1, 1)), isTrue);
      expect(await pictureFits(png(19999, 2000)), isTrue);
      expect(await pictureFits(png(20000, 20000)), isFalse);
      expect(await pictureFits(png(60000, 1)), isFalse);
      expect(await pictureFits(png(5000, 5000), maxPixels: 16000000), isFalse);
      expect(await pictureFits(Uint8List.fromList([1, 2, 3])), isFalse);
      expect(await shrinkAvatar(png(20000, 20000)), isNull);
      expect(await shrinkAvatar(png(1, 1)), isNotNull);
    });
  });
}
