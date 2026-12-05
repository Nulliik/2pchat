import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';

import '../theme/twopchat_theme.dart';

import '../l10n/app_localizations.dart';
import 'profile_dialog.dart';
import '../peer/peer_notifications.dart';
import '../peer/peer_route_labels.dart';
import '../peer/peer_routes.dart';
import '../update/update_page.dart';
import '../update/update_service.dart';
import 'background_mode.dart';

/// Settings destination shared by Android and Windows. Platform-only controls
/// are supplied by the caller only on the platform that supports them.
class SettingsPage extends StatefulWidget {
  const SettingsPage({
    super.key,
    required this.notifications,
    required this.background,
    required this.onBack,
    this.onProfile,
    this.profileName = '',
    this.profileAvatar,
    this.onErase,
    this.onLock,
    this.onNetwork,
    this.onYggdrasil,
    this.onTor,
    this.onTrackers,
    this.onTraffic,
    this.onNetworkReset,
    this.onNetworkDebugger,
    this.updates,
    this.accent = TwopchatAccent.mint,
    this.onAccentChanged,
    this.themeMode = ThemeMode.system,
    this.onThemeModeChanged,
    this.amoled = false,
    this.onAmoledChanged,
    this.locale = const Locale('en'),
    this.onLocaleChanged,
    this.reduceMotion = false,
    this.onReduceMotionChanged,
  });

  final PeerNotifications? notifications;
  final bool? background;
  final VoidCallback onBack;
  final VoidCallback? onProfile;
  final String profileName;
  final Uint8List? profileAvatar;
  final VoidCallback? onErase;
  final VoidCallback? onLock;
  final VoidCallback? onNetwork;
  final VoidCallback? onYggdrasil;
  final VoidCallback? onTor;
  final VoidCallback? onTrackers;
  final VoidCallback? onTraffic;
  final VoidCallback? onNetworkReset;
  final VoidCallback? onNetworkDebugger;
  final UpdateService? updates;
  final TwopchatAccent accent;
  final ValueChanged<TwopchatAccent>? onAccentChanged;
  final ThemeMode themeMode;
  final ValueChanged<ThemeMode>? onThemeModeChanged;
  final bool amoled;
  final ValueChanged<bool>? onAmoledChanged;
  final Locale locale;
  final ValueChanged<Locale>? onLocaleChanged;
  final bool reduceMotion;
  final ValueChanged<bool>? onReduceMotionChanged;

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  late bool? _background = widget.background;
  bool _busy = false;
  bool _unavailable = false;

  Future<void> _setNotifications(
    PeerNotifications notifications,
    bool value,
  ) async {
    setState(() => _busy = true);
    var changed = false;
    try {
      changed = await notifications.setEnabled(value);
    } catch (_) {}
    if (mounted) {
      setState(() {
        _busy = false;
        _unavailable = !changed;
      });
    }
  }

  Future<void> _erase(VoidCallback erase) async {
    final strings = AppLocalizations.of(context);
    final sure = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(strings.eraseProfile),
        content: Text(strings.eraseProfileHint),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(strings.cancel),
          ),
          FilledButton(
            key: const ValueKey('erase-confirm'),
            onPressed: () => Navigator.pop(context, true),
            child: Text(strings.eraseProfileConfirm),
          ),
        ],
      ),
    );
    if (sure == true && mounted) {
      Navigator.pop(context);
      erase();
    }
  }

  @override
  Widget build(BuildContext context) {
    final strings = AppLocalizations.of(context);
    final page = Scaffold(
      appBar: AppBar(
        leading: IconButton(
          tooltip: MaterialLocalizations.of(context).backButtonTooltip,
          icon: const Icon(Icons.arrow_back_rounded),
          onPressed: widget.onBack,
        ),
        title: Text(strings.settings),
      ),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 920),
            child: ListView(
              padding: const EdgeInsets.fromLTRB(20, 12, 20, 32),
              children: [
                if (widget.onProfile case final open?) ...[
                  Card(
                    child: ListTile(
                      key: const ValueKey('settings-profile'),
                      contentPadding: const EdgeInsets.symmetric(
                        horizontal: 20,
                        vertical: 8,
                      ),
                      leading: ProfileAvatar(
                        name: widget.profileName,
                        avatar: widget.profileAvatar,
                        radius: 28,
                      ),
                      title: Text(strings.profileTitle),
                      trailing: const Icon(Icons.chevron_right_rounded),
                      onTap: open,
                    ),
                  ),
                  const SizedBox(height: 24),
                ],
                if (widget.onAccentChanged != null ||
                    widget.onThemeModeChanged != null ||
                    widget.onLocaleChanged != null) ...[
                  _SectionLabel(title: strings.appearance),
                  Card(
                    clipBehavior: Clip.antiAlias,
                    child: Column(
                      children: [
                        if (widget.onThemeModeChanged case final change?)
                          ListTile(
                            key: const ValueKey('settings-theme-mode'),
                            leading: _SettingsIcon(
                              icon: Icons.brightness_6_outlined,
                              color: Colors.amber,
                            ),
                            title: Text(strings.themeModeTitle),
                            subtitle: Text(
                              _themeModeName(widget.themeMode, strings),
                            ),
                            trailing: const Icon(Icons.chevron_right_rounded),
                            onTap: () =>
                                _chooseThemeMode(context, change, strings),
                          ),
                        if (widget.onAccentChanged case final change?)
                          ListTile(
                            key: const ValueKey('settings-accent'),
                            leading: _SettingsIcon(
                              icon: Icons.palette_outlined,
                              color: widget.accent.color,
                            ),
                            title: Text(strings.accentColorTitle),
                            subtitle: Text(_accentName(widget.accent, strings)),
                            trailing: const Icon(Icons.chevron_right_rounded),
                            onTap: () =>
                                _chooseAccent(context, change, strings),
                          ),
                        if (widget.onAmoledChanged != null &&
                            widget.themeMode != ThemeMode.light)
                          SwitchListTile(
                            key: const ValueKey('settings-amoled'),
                            secondary: _SettingsIcon(
                              icon: Icons.dark_mode_outlined,
                              color: const Color(0xff78909c),
                            ),
                            title: Text(strings.amoledMode),
                            value: widget.amoled,
                            onChanged: widget.onAmoledChanged,
                          ),
                        if (widget.onReduceMotionChanged case final change?)
                          SwitchListTile(
                            key: const ValueKey('settings-reduce-motion'),
                            secondary: const _SettingsIcon(
                              icon: Icons.motion_photos_off_outlined,
                              color: Color(0xff42a5f5),
                            ),
                            title: Text(strings.reduceMotion),
                            value: widget.reduceMotion,
                            onChanged: change,
                          ),
                        if (widget.onLocaleChanged case final change?)
                          ListTile(
                            key: const ValueKey('settings-language'),
                            leading: const _SettingsIcon(
                              icon: Icons.language_rounded,
                              color: Color(0xff7e57c2),
                            ),
                            title: Text(strings.language),
                            // The language shown, also when it follows the system.
                            subtitle: Text(
                              _localeName(Localizations.localeOf(context)),
                            ),
                            trailing: const Icon(Icons.chevron_right_rounded),
                            onTap: () =>
                                _chooseLocale(context, change, strings),
                          ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 24),
                ],
                if (widget.onLock case final open?) ...[
                  _SectionLabel(title: strings.accountSecurity),
                  Card(
                    child: _SettingsRow(
                      key: const ValueKey('settings-lock'),
                      icon: Icons.lock_outline_rounded,
                      iconColor: const Color(0xff42a5f5),
                      title: strings.lockSettings,
                      onTap: open,
                    ),
                  ),
                  const SizedBox(height: 24),
                ],
                if (widget.notifications != null ||
                    widget.background != null) ...[
                  _SectionLabel(title: strings.messaging),
                  Card(
                    clipBehavior: Clip.antiAlias,
                    child: Column(
                      children: [
                        if (widget.notifications case final notifications?) ...[
                          SwitchListTile(
                            key: const ValueKey('settings-notifications'),
                            secondary: const _SettingsIcon(
                              icon: Icons.notifications_outlined,
                              color: Color(0xffef5350),
                            ),
                            title: Text(strings.notifications),
                            subtitle: _unavailable
                                ? Text(strings.notificationUnavailable)
                                : null,
                            value: notifications.enabled,
                            onChanged: _busy
                                ? null
                                : (value) =>
                                      _setNotifications(notifications, value),
                          ),
                          if (notifications.enabled) ...[
                            SwitchListTile(
                              key: const ValueKey('settings-notification-text'),
                              title: Text(strings.notificationShowText),
                              value: notifications.showMessageText,
                              onChanged: (value) async {
                                await notifications.setShowMessageText(value);
                                if (mounted) setState(() {});
                              },
                            ),
                            SwitchListTile(
                              key: const ValueKey(
                                'settings-notification-reply',
                              ),
                              title: Text(strings.notificationQuickReply),
                              value: notifications.quickReply,
                              onChanged: (value) async {
                                await notifications.setQuickReply(value);
                                if (mounted) setState(() {});
                              },
                            ),
                          ],
                        ],
                        if (_background case final background?)
                          SwitchListTile(
                            key: const ValueKey('settings-background'),
                            secondary: const _SettingsIcon(
                              icon: Icons.sync_rounded,
                              color: Color(0xff26a69a),
                            ),
                            title: Text(strings.backgroundMode),
                            subtitle: Text(strings.backgroundModeHint),
                            value: background,
                            onChanged: (value) async {
                              await BackgroundMode.setEnabled(value);
                              if (mounted) setState(() => _background = value);
                            },
                          ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 24),
                ],
                if (widget.onNetwork != null ||
                    widget.onYggdrasil != null ||
                    widget.onTor != null ||
                    widget.onTrackers != null ||
                    widget.onTraffic != null ||
                    widget.onNetworkReset != null ||
                    widget.onNetworkDebugger != null) ...[
                  _SectionLabel(title: strings.network),
                  Card(
                    clipBehavior: Clip.antiAlias,
                    child: Column(
                      children: [
                        if (widget.onNetwork case final open?)
                          _SettingsRow(
                            key: const ValueKey('settings-network'),
                            icon: Icons.hub_outlined,
                            iconColor: const Color(0xff26a69a),
                            title: strings.network,
                            subtitle: strings.networkSummary,
                            onTap: open,
                          ),
                        if (widget.onYggdrasil case final open?)
                          _SettingsRow(
                            key: const ValueKey('settings-yggdrasil'),
                            icon: Icons.device_hub_rounded,
                            iconColor: const Color(0xffab47bc),
                            title: peerRouteLabel(strings, PeerRoute.yggdrasil),
                            onTap: open,
                          ),
                        if (widget.onTor case final open?)
                          _SettingsRow(
                            key: const ValueKey('settings-tor'),
                            icon: Icons.security_rounded,
                            iconColor: const Color(0xff42a5f5),
                            title: peerRouteLabel(strings, PeerRoute.tor),
                            onTap: open,
                          ),
                        if (widget.onTrackers case final open?)
                          _SettingsRow(
                            key: const ValueKey('settings-trackers'),
                            icon: Icons.travel_explore_rounded,
                            iconColor: const Color(0xff29b6f6),
                            title: strings.networkTrackers,
                            onTap: open,
                          ),
                        if (widget.onTraffic case final open?)
                          _SettingsRow(
                            key: const ValueKey('settings-traffic'),
                            icon: Icons.data_usage_rounded,
                            iconColor: const Color(0xff5c9df5),
                            title: strings.traffic,
                            onTap: open,
                          ),
                        if (widget.onNetworkDebugger case final open?)
                          _SettingsRow(
                            key: const ValueKey('settings-network-debugger'),
                            icon: Icons.terminal_rounded,
                            iconColor: const Color(0xff00acc1),
                            title: strings.networkDebugger,
                            onTap: open,
                          ),
                        if (widget.onNetworkReset case final open?)
                          _SettingsRow(
                            key: const ValueKey('settings-network-reset'),
                            icon: Icons.restart_alt_rounded,
                            iconColor: const Color(0xffffa726),
                            title: strings.networkReset,
                            onTap: open,
                          ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 24),
                ],
                if (widget.updates case final updates?) ...[
                  _SectionLabel(title: strings.updates),
                  Card(
                    child: _SettingsRow(
                      key: const ValueKey('settings-updates'),
                      icon: Icons.system_update_outlined,
                      iconColor: const Color(0xff26a69a),
                      title: strings.updates,
                      subtitle: updates.found == null
                          ? strings.updateVersion(appVersion)
                          : strings.updateFound(updates.found!.version),
                      onTap: () => UpdatePage.open(context, updates),
                    ),
                  ),
                ],
                if (widget.onErase case final erase?) ...[
                  const SizedBox(height: 24),
                  _SectionLabel(title: strings.destructiveActions),
                  Card(
                    child: _SettingsRow(
                      key: const ValueKey('settings-erase'),
                      icon: Icons.delete_outline_rounded,
                      title: strings.eraseProfile,
                      destructive: true,
                      onTap: () => _erase(erase),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
    // Every row as high as the others, with room around its icon: a row
    // without a subtitle is otherwise only as high as the icon.
    return ListTileTheme(
      data: const ListTileThemeData(
        minTileHeight: settingsRowHeight,
        minVerticalPadding: 8,
        visualDensity: VisualDensity.standard,
        contentPadding: EdgeInsets.symmetric(horizontal: 16),
      ),
      child: page,
    );
  }
}

String _themeModeName(ThemeMode mode, AppLocalizations strings) =>
    switch (mode) {
      ThemeMode.system => strings.themeSystem,
      ThemeMode.light => strings.themeLight,
      ThemeMode.dark => strings.themeDark,
    };

String _accentName(TwopchatAccent accent, AppLocalizations strings) =>
    switch (accent) {
      TwopchatAccent.mint => strings.accentMint,
      TwopchatAccent.cerulean => strings.accentCerulean,
      TwopchatAccent.purple => strings.accentPurple,
      TwopchatAccent.amber => strings.accentAmber,
    };

String _localeName(Locale locale) => switch (locale.languageCode) {
  'ru' => 'Русский',
  _ => 'English',
};

Future<void> _chooseThemeMode(
  BuildContext context,
  ValueChanged<ThemeMode> changed,
  AppLocalizations strings,
) async {
  final selected = await showModalBottomSheet<ThemeMode>(
    context: context,
    builder: (context) => SafeArea(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final mode in ThemeMode.values)
            ListTile(
              title: Text(_themeModeName(mode, strings)),
              trailing: mode == ThemeMode.system
                  ? const Icon(Icons.check)
                  : null,
              onTap: () => Navigator.pop(context, mode),
            ),
        ],
      ),
    ),
  );
  if (selected != null) changed(selected);
}

Future<void> _chooseAccent(
  BuildContext context,
  ValueChanged<TwopchatAccent> changed,
  AppLocalizations strings,
) async {
  final selected = await showModalBottomSheet<TwopchatAccent>(
    context: context,
    builder: (context) => SafeArea(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final accent in TwopchatAccent.values)
            ListTile(
              leading: CircleAvatar(backgroundColor: accent.color),
              title: Text(_accentName(accent, strings)),
              onTap: () => Navigator.pop(context, accent),
            ),
        ],
      ),
    ),
  );
  if (selected != null) changed(selected);
}

Future<void> _chooseLocale(
  BuildContext context,
  ValueChanged<Locale> changed,
  AppLocalizations strings,
) async {
  final selected = await showModalBottomSheet<Locale>(
    context: context,
    builder: (context) => SafeArea(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          ListTile(
            title: Text(strings.languageEnglish),
            onTap: () => Navigator.pop(context, const Locale('en')),
          ),
          ListTile(
            title: Text(strings.languageRussian),
            onTap: () => Navigator.pop(context, const Locale('ru')),
          ),
        ],
      ),
    ),
  );
  if (selected != null) changed(selected);
}

class _SectionLabel extends StatelessWidget {
  const _SectionLabel({required this.title});
  final String title;
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(4, 0, 4, 12),
    child: Text(
      title,
      style: Theme.of(context).textTheme.titleMedium
          ?.copyWith(fontWeight: FontWeight.w600),
    ),
  );
}

/// The least height of a settings row.
const settingsRowHeight = 64.0;

class _SettingsIcon extends StatelessWidget {
  const _SettingsIcon({required this.icon, required this.color});

  final IconData icon;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 40,
      height: 40,
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(12),
      ),
      alignment: Alignment.center,
      child: Icon(icon, color: color, size: 22),
    );
  }
}

class _SettingsRow extends StatelessWidget {
  const _SettingsRow({
    super.key,
    required this.icon,
    required this.title,
    this.subtitle,
    this.onTap,
    this.destructive = false,
    this.iconColor,
  });
  final IconData icon;
  final String title;
  final String? subtitle;
  final VoidCallback? onTap;
  final bool destructive;
  final Color? iconColor;
  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final tint = destructive
        ? colors.error
        : iconColor ?? colors.onSurfaceVariant;
    return ListTile(
      leading: _SettingsIcon(icon: icon, color: tint),
      title: Text(
        title,
        style: destructive ? TextStyle(color: colors.error) : null,
      ),
      subtitle: subtitle == null ? null : Text(subtitle!),
      trailing: const Icon(Icons.chevron_right_rounded),
      onTap: onTap,
    );
  }
}
