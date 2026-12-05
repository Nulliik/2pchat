import 'package:flutter_test/flutter_test.dart';
import 'package:twopchat_preview/messenger/address_search.dart';

void main() {
  test('a search address is the name and the whole code of 20 hex digits', () {
    final full = parseSearchAddress(' Anna Smith # A1B2C3D4-E5F6-A7B8-C9D0 ');
    expect(full?.name, 'Anna Smith');
    expect(full?.code, 'a1b2c3d4e5f6a7b8c9d0');
    // The last '#' starts the code.
    expect(parseSearchAddress('a#b#a1b2c3d4e5f6a7b8c9d0')?.name, 'a#b');
    for (final wrong in [
      'anna',
      '#a1b2c3d4',
      'anna#',
      'anna#a1b2c3d',
      // The eight digits of the Kotlin client are too few now.
      'anna#a1b2c3d4',
      'anna#a1b2c3d4e5f6a7b8c9d',
      'anna#a1b2c3d4e5f6a7b8c9d0e',
      'anna#a1b2c3dg',
    ]) {
      expect(parseSearchAddress(wrong), isNull, reason: wrong);
    }
  });
}
