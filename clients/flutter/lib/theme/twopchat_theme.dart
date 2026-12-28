import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

const _defaultLightBackground = Color(0xfff3f2ec);
const _darkBackground = Color(0xff0b0e14);
const _stealthBlack = Color(0xff090a0c);
const _lightSurface = Color(0xfffefcf8);
const _lightInk = Color(0xff19231e);
const _lightInkVariant = Color(0xff4c5b53);
const _lightOutline = Color(0xff66756d);
const _lightOutlineVariant = Color(0xffccd5cc);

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
      primary: Color(0xff0a6a50),
      container: Color(0xffbdead8),
      onContainer: Color(0xff053c2c),
      secondary: Color(0xff17251f),
      raisedSurface: Color(0xffe8ece4),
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
      primary: Color(0xff0a63c2),
      container: Color(0xffcfe4fc),
      onContainer: Color(0xff0a2f55),
      secondary: Color(0xff10243a),
      raisedSurface: Color(0xffe6ecf2),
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
      primary: Color(0xff7c3ac8),
      container: Color(0xffefe3fa),
      onContainer: Color(0xff3b1b62),
      secondary: Color(0xff251635),
      raisedSurface: Color(0xffece7f1),
    ),
    dark: (
      primary: Color(0xffbf5af2),
      container: Color(0xff3b2050),
      onContainer: Color(0xfff3e8ff),
      secondary: Color(0xffcdb8e3),
      raisedSurface: Color(0xff1e1728),
    ),
    lightBackground: Color(0xfff4f2f9),
  ),
  amber(
    light: (
      primary: Color(0xff9a4a06),
      container: Color(0xfffbebc7),
      onContainer: Color(0xff5d2f06),
      secondary: Color(0xff2d1d0c),
      raisedSurface: Color(0xffeee9de),
    ),
    dark: (
      primary: Color(0xffff9500),
      container: Color(0xff4b2a09),
      onContainer: Color(0xfffef3c7),
      secondary: Color(0xffe0bc95),
      raisedSurface: Color(0xff231c14),
    ),
    lightBackground: Color(0xfff5f2ea),
  ),
  rose(
    light: (
      primary: Color(0xffb4235a),
      container: Color(0xffffd9e5),
      onContainer: Color(0xff5f1230),
      secondary: Color(0xff321923),
      raisedSurface: Color(0xfff0e7eb),
    ),
    dark: (
      primary: Color(0xffff6b9a),
      container: Color(0xff5b2338),
      onContainer: Color(0xffffdce8),
      secondary: Color(0xffe9b8ca),
      raisedSurface: Color(0xff281a22),
    ),
    lightBackground: Color(0xfff8f0f3),
  ),
  coral(
    light: (
      primary: Color(0xffb52d24),
      container: Color(0xffffdad5),
      onContainer: Color(0xff65140e),
      secondary: Color(0xff351c19),
      raisedSurface: Color(0xfff1e7e4),
    ),
    dark: (
      primary: Color(0xffff786e),
      container: Color(0xff602722),
      onContainer: Color(0xffffded9),
      secondary: Color(0xffefb9b2),
      raisedSurface: Color(0xff291b1a),
    ),
    lightBackground: Color(0xfff8f1ee),
  ),
  teal(
    light: (
      primary: Color(0xff006b63),
      container: Color(0xffb8eee6),
      onContainer: Color(0xff003d38),
      secondary: Color(0xff142522),
      raisedSurface: Color(0xffe3eeeb),
    ),
    dark: (
      primary: Color(0xff48d8c8),
      container: Color(0xff164943),
      onContainer: Color(0xffc4f7ef),
      secondary: Color(0xffa0c9c3),
      raisedSurface: Color(0xff192522),
    ),
    lightBackground: Color(0xffeff5f2),
  ),
  indigo(
    light: (
      primary: Color(0xff4b50b5),
      container: Color(0xffdfe0ff),
      onContainer: Color(0xff25296d),
      secondary: Color(0xff1c1d35),
      raisedSurface: Color(0xffe9e9f1),
    ),
    dark: (
      primary: Color(0xffaeb2ff),
      container: Color(0xff34386d),
      onContainer: Color(0xffe2e3ff),
      secondary: Color(0xffc1c2e1),
      raisedSurface: Color(0xff1e1f2d),
    ),
    lightBackground: Color(0xfff1f1f8),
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

/// Dark icons on the light paper, light icons on dark surfaces.
SystemUiOverlayStyle twopchatSystemOverlayStyle(Brightness brightness) {
  final dark = brightness == Brightness.dark;
  return SystemUiOverlayStyle(
    statusBarColor: Colors.transparent,
    statusBarIconBrightness: dark ? Brightness.light : Brightness.dark,
    statusBarBrightness: dark ? Brightness.dark : Brightness.light,
    systemNavigationBarColor: Colors.transparent,
    systemNavigationBarDividerColor: Colors.transparent,
    systemNavigationBarIconBrightness: dark
        ? Brightness.light
        : Brightness.dark,
  );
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
      ? (dark ? const Color(0xff242b35) : const Color(0xffdde4da))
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
        tertiaryContainer: dark ? null : const Color(0xfff3ded0),
        onTertiaryContainer: dark ? null : const Color(0xff4a2412),
        surface: black
            ? _stealthBlack
            : dark
            ? const Color(0xff161b22)
            : _lightSurface,
        onSurface: dark ? const Color(0xffeaecef) : _lightInk,
        onSurfaceVariant: dark ? const Color(0xffa3a9b3) : _lightInkVariant,
        surfaceContainerLowest: dark ? background : _lightSurface,
        surfaceContainerLow: black
            ? _stealthBlack
            : dark
            ? const Color(0xff11151d)
            : _lightSurface,
        surfaceContainer: black
            ? accent._amoledContainer
            : dark
            ? const Color(0xff161b22)
            : Color.alphaBlend(
                Colors.black.withValues(alpha: 0.04),
                background,
              ),
        surfaceContainerHigh: raisedSurface,
        surfaceContainerHighest: highestSurface,
        outline: dark ? const Color(0xff79818b) : _lightOutline,
        outlineVariant: dark ? const Color(0xff303743) : _lightOutlineVariant,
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
      centerTitle: false,
      titleTextStyle: base.textTheme.titleLarge?.copyWith(
        color: colors.onSurface,
        fontWeight: FontWeight.w700,
      ),
    ),
    dividerTheme: DividerThemeData(
      color: colors.outlineVariant,
      thickness: 1,
      space: 1,
    ),
    cardTheme: CardThemeData(
      color: colors.surfaceContainerLow,
      elevation: 0,
      margin: EdgeInsets.zero,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(18),
        side: BorderSide(color: colors.outlineVariant),
      ),
    ),
    dialogTheme: DialogThemeData(
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
      backgroundColor: dark ? colors.surfaceContainerHigh : colors.surface,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(28),
        side: BorderSide(color: colors.outlineVariant),
      ),
      titleTextStyle: base.textTheme.headlineSmall?.copyWith(
        color: colors.onSurface,
        fontWeight: FontWeight.w700,
      ),
      contentTextStyle: base.textTheme.bodyLarge?.copyWith(
        color: colors.onSurface,
      ),
      actionsPadding: const EdgeInsets.fromLTRB(20, 8, 20, 20),
    ),
    bottomSheetTheme: BottomSheetThemeData(
      backgroundColor: dark ? colors.surfaceContainerHigh : colors.surface,
      modalBackgroundColor: dark ? colors.surfaceContainerHigh : colors.surface,
      surfaceTintColor: Colors.transparent,
      showDragHandle: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
      ),
    ),
    popupMenuTheme: PopupMenuThemeData(
      color: dark ? colors.surfaceContainerHigh : colors.surface,
      surfaceTintColor: Colors.transparent,
      elevation: 8,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(20),
        side: BorderSide(color: colors.outlineVariant),
      ),
    ),
    listTileTheme: ListTileThemeData(
      iconColor: colors.onSurfaceVariant,
      textColor: colors.onSurface,
      minLeadingWidth: 40,
      minVerticalPadding: 8,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        minimumSize: const Size(48, 48),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        minimumSize: const Size(48, 48),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
        side: BorderSide(color: colors.outline),
      ),
    ),
    navigationBarTheme: NavigationBarThemeData(
      backgroundColor: colors.surface,
      indicatorColor: colors.primaryContainer,
      elevation: 0,
      height: 72,
      labelTextStyle: WidgetStatePropertyAll(
        base.textTheme.labelMedium?.copyWith(fontWeight: FontWeight.w600),
      ),
    ),
    navigationRailTheme: NavigationRailThemeData(
      backgroundColor: colors.surface,
      indicatorColor: colors.primaryContainer,
      groupAlignment: -0.7,
      labelType: NavigationRailLabelType.all,
    ),
    inputDecorationTheme: InputDecorationThemeData(
      filled: true,
      fillColor: colors.surfaceContainerHigh,
      contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(14),
        borderSide: BorderSide(color: colors.outline),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(14),
        borderSide: BorderSide(color: colors.outline),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(14),
        borderSide: BorderSide(color: colors.primary, width: 2),
      ),
    ),
    textTheme: base.textTheme.copyWith(
      bodyLarge: base.textTheme.bodyLarge?.copyWith(fontSize: 16, height: 1.45),
      bodyMedium: base.textTheme.bodyMedium?.copyWith(height: 1.4),
      titleMedium: base.textTheme.titleMedium?.copyWith(
        fontWeight: FontWeight.w600,
      ),
    ),
  );
}
