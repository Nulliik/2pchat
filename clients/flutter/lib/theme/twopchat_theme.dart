import 'package:material_ui/material_ui.dart';

const _defaultLightBackground = Color(0xfff0f4f8);
const _darkBackground = Color(0xff0b0e14);
const _stealthBlack = Color(0xff090a0c);

typedef _Palette = ({
  Color primary,
  Color container,
  Color onContainer,
  Color secondary,
  Color raisedSurface,
});

/// The fixed accent schemes from the Android client.
///
/// The names match the legacy `accentScheme` values.
enum TwopchatAccent {
  mint(
    light: (
      primary: Color(0xff007656),
      container: Color(0xffb8f0dc),
      onContainer: Color(0xff00382a),
      secondary: Color(0xff0f1d1a),
      raisedSurface: Color(0xffedf2f7),
    ),
    dark: (
      primary: Color(0xff4ce0a6),
      container: Color(0xff214638),
      onContainer: Color(0xffc6f7e5),
      secondary: Color(0xff9dbeb0),
      raisedSurface: Color(0xff1c212a),
    ),
  ),
  cerulean(
    light: (
      primary: Color(0xff0066d7),
      container: Color(0xffcce4ff),
      onContainer: Color(0xff001f4a),
      secondary: Color(0xff002d5a),
      raisedSurface: Color(0xffe2e8f0),
    ),
    dark: (
      primary: Color(0xff0a84ff),
      container: Color(0xff002d5a),
      onContainer: Color(0xffcce4ff),
      secondary: Color(0xffa6c3fb),
      raisedSurface: Color(0xff1c212a),
    ),
    amoledContainer: Color(0xff111722),
    amoledRaisedSurface: Color(0xff1a2233),
  ),
  purple(
    light: (
      primary: Color(0xff9333ea),
      container: Color(0xfff3e8ff),
      onContainer: Color(0xff3b0764),
      secondary: Color(0xff230d35),
      raisedSurface: Color(0xfff3f0f9),
    ),
    dark: (
      primary: Color(0xffbf5af2),
      container: Color(0xff3b2050),
      onContainer: Color(0xfff3e8ff),
      secondary: Color(0xffcdb8e3),
      raisedSurface: Color(0xff1e1728),
    ),
    lightBackground: Color(0xfffaf8fd),
  ),
  amber(
    light: (
      primary: Color(0xffa34f08),
      container: Color(0xfffef3c7),
      onContainer: Color(0xff78350f),
      secondary: Color(0xff331d00),
      raisedSurface: Color(0xfff5f3ed),
    ),
    dark: (
      primary: Color(0xffff9500),
      container: Color(0xff4b2a09),
      onContainer: Color(0xfffef3c7),
      secondary: Color(0xffe0bc95),
      raisedSurface: Color(0xff231c14),
    ),
    lightBackground: Color(0xfffaf9f5),
  );

  const TwopchatAccent({
    required this._light,
    required this._dark,
    this._lightBackground = _defaultLightBackground,
    this._amoledContainer = const Color(0xff111417),
    this._amoledRaisedSurface = const Color(0xff1a1f24),
  });

  final _Palette _light;
  final _Palette _dark;
  final Color _lightBackground;
  final Color _amoledContainer;
  final Color _amoledRaisedSurface;

  Color get color => _light.primary;
}

/// Builds shared component styles. AMOLED applies to dark brightness.
ThemeData twopchatTheme(
  Brightness brightness, {
  TwopchatAccent accent = TwopchatAccent.mint,
  bool amoled = false,
}) {
  final dark = brightness == Brightness.dark;
  final black = dark && amoled;
  final palette = dark ? accent._dark : accent._light;
  final background = black
      ? Colors.black
      : dark
      ? _darkBackground
      : accent._lightBackground;
  final raisedSurface = black
      ? accent._amoledRaisedSurface
      : palette.raisedSurface;
  final highestSurface = accent == TwopchatAccent.mint && !black
      ? (dark ? const Color(0xff242b35) : const Color(0xffe8eef5))
      : Color.alphaBlend(
          (dark ? Colors.white : Colors.black).withValues(alpha: 0.04),
          raisedSurface,
        );
  // The light Mint, Blue and Amber accents are deepened to keep white labels
  // readable, including at the lighter end of the outgoing bubble gradient.
  final colors =
      ColorScheme.fromSeed(
        seedColor: palette.primary,
        brightness: brightness,
      ).copyWith(
        primary: palette.primary,
        onPrimary: dark ? _stealthBlack : Colors.white,
        primaryContainer: palette.container,
        onPrimaryContainer: palette.onContainer,
        secondary: palette.secondary,
        surface: black
            ? _stealthBlack
            : dark
            ? const Color(0xff161b22)
            : Colors.white,
        onSurface: dark ? const Color(0xffeaecef) : const Color(0xff0f172a),
        onSurfaceVariant: dark
            ? const Color(0xffa3a9b3)
            : const Color(0xff526278),
        surfaceContainerLowest: dark ? background : Colors.white,
        surfaceContainerLow: black
            ? _stealthBlack
            : dark
            ? const Color(0xff11151d)
            : const Color(0xfff8fafc),
        surfaceContainer: black
            ? accent._amoledContainer
            : dark
            ? const Color(0xff161b22)
            : background,
        surfaceContainerHigh: raisedSurface,
        surfaceContainerHighest: highestSurface,
        outline: dark ? const Color(0xff79818b) : const Color(0xff738197),
        outlineVariant: dark
            ? const Color(0xff303743)
            : const Color(0xffdce4ed),
      );
  final base = ThemeData(
    colorScheme: colors,
    scaffoldBackgroundColor: background,
  );
  return base.copyWith(
    appBarTheme: AppBarThemeData(
      backgroundColor: colors.surface,
      foregroundColor: colors.onSurface,
      scrolledUnderElevation: 0,
    ),
    dividerTheme: DividerThemeData(color: colors.outlineVariant),
    inputDecorationTheme: InputDecorationThemeData(
      filled: true,
      fillColor: colors.surfaceContainerHigh,
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(16),
        borderSide: BorderSide(color: colors.outlineVariant),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(16),
        borderSide: BorderSide(color: colors.outlineVariant),
      ),
    ),
    textTheme: base.textTheme.copyWith(
      bodyLarge: base.textTheme.bodyLarge?.copyWith(
        fontSize: 16,
        height: 1.5,
        letterSpacing: 0.5,
      ),
    ),
  );
}
