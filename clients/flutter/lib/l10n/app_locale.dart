import 'package:flutter/widgets.dart';

const appSupportedLocales = [
  Locale('en'),
  Locale('ru'),
  Locale('de'),
  Locale('es'),
  Locale('fr'),
  Locale('pt'),
  Locale('tr'),
];

Locale resolveAppLocale({
  required Locale? preference,
  required List<Locale> platformLocales,
}) {
  const fallback = Locale('en');
  if (preference case final selected?) {
    if (!appSupportedLocales.any(
      (locale) => locale.languageCode == selected.languageCode,
    )) {
      return fallback;
    }
    return basicLocaleListResolution([selected], appSupportedLocales);
  }

  if (platformLocales.isEmpty) return fallback;
  return basicLocaleListResolution(platformLocales, appSupportedLocales);
}
