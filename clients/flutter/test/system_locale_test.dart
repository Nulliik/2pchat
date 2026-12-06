import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:twopchat_preview/main.dart';

void main() {
  test('uses the first supported system language', () {
    expect(
      resolveAppLocale(
        preference: null,
        platformLocales: const [Locale('fr', 'CA'), Locale('ru')],
      ),
      const Locale('fr'),
    );
  });

  test('uses English when the system language is unsupported', () {
    expect(
      resolveAppLocale(
        preference: null,
        platformLocales: const [Locale('ja'), Locale('ru', 'RU')],
      ),
      const Locale('en'),
    );
  });

  test('keeps an explicitly selected language ahead of system preferences', () {
    expect(
      resolveAppLocale(
        preference: const Locale('de'),
        platformLocales: const [Locale('ru')],
      ),
      const Locale('de'),
    );
  });
}
