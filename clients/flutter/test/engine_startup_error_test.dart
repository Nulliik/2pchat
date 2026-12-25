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

  test('preserves Dart FFI failure codes', () {
    expect(
      engineFailureCode(const EngineFailure('native-ffi-symbol')),
      'native-ffi-symbol',
    );
  });

  test('classifies FFI load failures without exposing paths', () {
    final error = ArgumentError(
      'Failed to load dynamic library \'lib2pchat_preview.so\': '
      'dlopen failed: library "lib2pchat_preview.so" not found '
      'in /data/app/private/lib/arm64',
    );

    final code = nativeLibraryFailureCode(error);
    expect(code, 'native-ffi-not-found');
    expect(code.contains('/data'), isFalse);
    expect(code.contains('private'), isFalse);
  });

  test('classifies FFI symbol, ABI and alignment failures', () {
    expect(
      nativeLibraryFailureCode(
        ArgumentError('Failed to lookup symbol \'EngineClient\''),
        symbol: true,
      ),
      'native-ffi-symbol',
    );
    expect(
      nativeLibraryFailureCode(
        ArgumentError(
          'dlopen failed: "/data/app/lib/arm64/lib2pchat_preview.so" '
          'is 32-bit instead of 64-bit',
        ),
      ),
      'native-ffi-abi',
    );
    expect(
      nativeLibraryFailureCode(
        ArgumentError('dlopen failed: not PAGE(16384)-aligned'),
      ),
      'native-ffi-alignment',
    );
  });

  test(
    'uses generic code for raw argument errors and unexpected exceptions',
    () {
      // Not a failure to load the library: those are an EngineFailure.
      expect(engineFailureCode(ArgumentError('private details')), 'unexpected');
      expect(engineFailureCode(RangeError.index(1, [])), 'unexpected');
      expect(engineFailureCode(StateError('/private/path')), 'unexpected');
    },
  );
}
