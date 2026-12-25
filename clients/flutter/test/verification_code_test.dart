import 'package:flutter_test/flutter_test.dart';
import 'package:twopchat_preview/messenger/messenger_hub.dart';

void main() {
  test('fingerprint comparison code is symmetric and readable', () {
    const first = 'AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=';
    const second = 'BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBB=';
    final forward = MessengerHub.fingerprintVerificationCode(first, second);
    final reverse = MessengerHub.fingerprintVerificationCode(second, first);

    expect(forward, reverse);
    expect(forward, matches(RegExp(r'^(?:[0-9A-F]{4} ){5}[0-9A-F]{4}$')));
  });
}
