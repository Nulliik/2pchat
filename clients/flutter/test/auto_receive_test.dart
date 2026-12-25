import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:twopchat_preview/messenger/messenger_hub.dart';

void main() {
  const mib = 1024 * 1024;
  String meta(int size, [String name = 'report.pdf']) =>
      jsonEncode({'file_name': name, 'file_size': size});

  test('ordinary files require opt-in and a strictly smaller size', () {
    expect(isUnaskedOffer(meta(1)), isFalse);
    expect(isUnaskedOffer(meta(0), limitMiB: 1), isFalse);
    expect(isUnaskedOffer(meta(1), limitMiB: 999), isFalse);
    for (final limit in MessengerHub.autoReceiveOptions.where((v) => v > 0)) {
      expect(isUnaskedOffer(meta(limit * mib - 1), limitMiB: limit), isTrue);
      expect(isUnaskedOffer(meta(limit * mib), limitMiB: limit), isFalse);
      expect(isUnaskedOffer(meta(limit * mib + 1), limitMiB: limit), isFalse);
    }
  });

  test('existing voice and sticker exceptions keep their own limits', () {
    expect(isUnaskedOffer(meta(5 * mib, 'voice_1.ogg')), isTrue);
    expect(isUnaskedOffer(meta(5 * mib + 1, 'voice_1.ogg')), isFalse);
    expect(isUnaskedOffer(meta(mib, '2psticker_a.webp')), isTrue);
    expect(isUnaskedOffer(meta(mib + 1, '2psticker_a.webp')), isFalse);
  });
}
