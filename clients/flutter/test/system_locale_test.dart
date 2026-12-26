import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:twopchat_preview/l10n/app_locale.dart';

void main() {
  test('uses the first supported system language', () {
    expect(
      resolveAppLocale(
        preference: null,
        platformLocales: const [Locale('ru', 'RU'), Locale('en')],
      ),
      const Locale('ru'),
    );
  });

  test(
    'uses the next supported system language when the first is unsupported',
    () {
      expect(
        resolveAppLocale(
        preference: null,
        platformLocales: const [Locale('ja', 'JP'), Locale('ru')],
        ),
        const Locale('ru'),
      );
    },
  );

  test('uses English when all system languages are unsupported', () {
    expect(
      resolveAppLocale(preference: null, platformLocales: const [Locale('ja')]),
      const Locale('en'),
    );
  });

  test('keeps an explicitly selected supported language ahead of system preferences', () {
    expect(
      resolveAppLocale(
        preference: const Locale('ru'),
        platformLocales: const [Locale('en')],
      ),
      const Locale('ru'),
    );
  });

  test('supports Turkish as a system and explicit language preference', () {
    expect(
      resolveAppLocale(
        preference: null,
        platformLocales: const [Locale('tr', 'TR')],
      ),
      const Locale('tr'),
    );
    expect(
      resolveAppLocale(
        preference: const Locale('tr'),
        platformLocales: const [Locale('en')],
      ),
      const Locale('tr'),
    );
  });

  test('falls back to English for an outdated unsupported preference', () {
    expect(
      resolveAppLocale(
        preference: const Locale('ja'),
        platformLocales: const [Locale('ru')],
      ),
      const Locale('en'),
    );
  });
}
