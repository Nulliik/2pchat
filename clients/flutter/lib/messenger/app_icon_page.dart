import 'dart:io';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../l10n/app_localizations.dart';

/// Launcher icons on Android. Each is an activity-alias in the manifest; the
/// ids match AppIcon.kt.
enum LauncherIcon {
  standard('default', Color(0xff0e1211), Color(0xff90facc)),
  blue('blue', Color(0xff0a84ff), Color(0xffffffff)),
  noir('noir', Color(0xff121212), Color(0xffcfab36)),
  neon('neon', Color(0xffffffff), Color(0xff9c4edc)),
  currency('currency', Color(0xff059669), Color(0xffffffff));

  const LauncherIcon(this.id, this.background, this.foreground);

  final String id;
  final Color background;
  final Color foreground;

  /// Whether the icon is shown under another name.
  bool get disguised => this == currency;

  static LauncherIcon byId(String? id) => values.firstWhere(
    (icon) => icon.id == id,
    orElse: () => LauncherIcon.standard,
  );
}

/// Reads and switches the launcher icon. Android only.
class AppIcons {
  const AppIcons({this.channel = const MethodChannel('2pchat/engine')});

  final MethodChannel channel;

  static bool get supported => Platform.isAndroid;

  Future<LauncherIcon> current() async {
    final reply = await channel.invokeMapMethod<String, Object?>('appIcon');
    return LauncherIcon.byId(reply?['current'] as String?);
  }

  Future<void> select(LauncherIcon icon) =>
      channel.invokeMethod<void>('setAppIcon', {'id': icon.id});
}

/// The launcher label of every icon except a disguised one; as in the manifest.
const _appLabel = '2PChat Preview';

class AppIconPage extends StatefulWidget {
  const AppIconPage({super.key, required this.icons});

  final AppIcons icons;

  static Future<void> open(BuildContext context, AppIcons icons) =>
      Navigator.of(context).push<void>(
        MaterialPageRoute(builder: (_) => AppIconPage(icons: icons)),
      );

  @override
  State<AppIconPage> createState() => _AppIconPageState();
}

class _AppIconPageState extends State<AppIconPage> {
  LauncherIcon? _current;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    LauncherIcon current;
    try {
      current = await widget.icons.current();
    } on PlatformException {
      current = LauncherIcon.standard;
    }
    if (mounted) setState(() => _current = current);
  }

  Future<void> _select(LauncherIcon icon) async {
    final previous = _current;
    if (icon == previous) return;
    setState(() => _current = icon);
    final messenger = ScaffoldMessenger.of(context);
    final strings = AppLocalizations.of(context);
    try {
      await widget.icons.select(icon);
    } on PlatformException {
      if (mounted) setState(() => _current = previous);
      return;
    }
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(strings.appIconChanged)));
  }

  String _styleName(LauncherIcon icon, AppLocalizations strings) =>
      switch (icon) {
        LauncherIcon.standard => strings.appIconMint,
        LauncherIcon.blue => strings.appIconBlue,
        LauncherIcon.noir => strings.appIconNoir,
        LauncherIcon.neon => strings.appIconNeon,
        LauncherIcon.currency => strings.appIconCurrency,
      };

  @override
  Widget build(BuildContext context) {
    final strings = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final current = _current;
    return Scaffold(
      appBar: AppBar(scrolledUnderElevation: 0, title: Text(strings.appIcon)),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(20, 8, 20, 32),
          children: [
            Text(
              strings.appIconHint,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 24),
            if (current == null)
              const Center(child: CircularProgressIndicator())
            else
              Wrap(
                spacing: 8,
                runSpacing: 20,
                children: [
                  for (final icon in LauncherIcon.values)
                    _IconChoice(
                      key: ValueKey('app-icon-${icon.id}'),
                      icon: icon,
                      label: icon.disguised
                          ? strings.appIconCurrency
                          : _appLabel,
                      semantics: _styleName(icon, strings),
                      selected: icon == current,
                      onTap: () => _select(icon),
                    ),
                ],
              ),
          ],
        ),
      ),
    );
  }
}

class _IconChoice extends StatelessWidget {
  const _IconChoice({
    super.key,
    required this.icon,
    required this.label,
    required this.semantics,
    required this.selected,
    required this.onTap,
  });

  final LauncherIcon icon;
  final String label;
  final String semantics;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Semantics(
      button: true,
      selected: selected,
      label: semantics,
      excludeSemantics: true,
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: onTap,
        child: SizedBox(
          width: 76,
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 6),
            child: Column(
              children: [
                Container(
                  padding: const EdgeInsets.all(3),
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    border: Border.all(
                      width: 2.5,
                      color: selected ? colors.primary : Colors.transparent,
                    ),
                  ),
                  child: Container(
                    width: 56,
                    height: 56,
                    decoration: BoxDecoration(
                      color: icon.background,
                      shape: BoxShape.circle,
                      border: Border.all(color: colors.outlineVariant),
                    ),
                    alignment: Alignment.center,
                    child: icon.disguised
                        ? Icon(
                            Icons.monetization_on,
                            color: icon.foreground,
                            size: 34,
                          )
                        : Image.asset(
                            'assets/app_icons/logo.png',
                            color: icon.foreground,
                            width: 36,
                            height: 36,
                          ),
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  label,
                  maxLines: 2,
                  textAlign: TextAlign.center,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.bodySmall
                      ?.copyWith(fontWeight: selected ? FontWeight.w600 : null),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
