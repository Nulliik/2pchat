import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:twopchat_preview/engine/engine_native.dart';
import 'package:twopchat_preview/engine/engine_startup_error.dart';

void main() {
  test('preserves native engine failure codes', () {
    expect(engineFailureCode(const EngineFailure('open')), 'open');
  });

  test('reads only the safe Android diagnostic code', () {
    expect(
      engineFailureCode(
        PlatformException(
          code: 'engine',
          message: 'Private platform detail',
          details: const {'diagnosticCode': 'identity-key'},
        ),
      ),
      'identity-key',
    );
  });

  test('uses the platform code when no diagnostic code is available', () {
    expect(engineFailureCode(PlatformException(code: 'profile')), 'profile');
  });

  test('does not expose arbitrary exception messages', () {
    expect(engineFailureCode(StateError('/private/path')), 'unexpected');
  });
}
