import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';

import '../theme/twopchat_theme.dart';
import '../keyboard_privacy.dart';

import '../l10n/app_localizations.dart';
import 'profile_dialog.dart';
import '../peer/peer_notifications.dart';
import '../peer/peer_route_labels.dart';
import '../peer/peer_routes.dart';
import '../update/update_page.dart';
import '../update/update_service.dart';
import 'app_icon_page.dart';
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
    this.onBlocked,
    this.linkPreviews,
    this.onLinkPreviewsChanged,
    this.onNetwork,
    this.onYggdrasil,
    this.onTor,
    this.onTrackers,
    this.onTraffic,
    this.onSpeechPacks,
    this.onStorage,
    this.onBackup,
    this.onMove,
    this.onNetworkReset,
    this.onNetworkDebugger,
    this.portMapping,
    this.onPortMappingChanged,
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
    this.networkHints = true,
    this.onNetworkHintsChanged,
    this.appIcons,
    this.section,
  });

  final PeerNotifications? notifications;
  final bool? background;
  final VoidCallback onBack;
  final VoidCallback? onProfile;
  final String profileName;
  final Uint8List? profileAvatar;
  final VoidCallback? onErase;
  final VoidCallback? onLock;
  final VoidCallback? onBlocked;

  /// Null hides the switch.
  final bool? linkPreviews;
  final ValueChanged<bool>? onLinkPreviewsChanged;
  final VoidCallback? onNetwork;
  final VoidCallback? onYggdrasil;
  final VoidCallback? onTor;
  final VoidCallback? onTrackers;
  final VoidCallback? onTraffic;
  final VoidCallback? onSpeechPacks;
  final VoidCallback? onStorage;
  final VoidCallback? onBackup;
  final VoidCallback? onMove;
  final VoidCallback? onNetworkReset;
  final VoidCallback? onNetworkDebugger;

  /// Whether the router port is opened automatically; null hides the switch.
  final bool? portMapping;
  final ValueChanged<bool>? onPortMappingChanged;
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
  final bool networkHints;
  final ValueChanged<bool>? onNetworkHintsChanged;

  /// The launcher icon chooser; null hides it.
  final AppIcons? appIcons;
  final SettingsSection? section;

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

enum SettingsSection { appearance, messaging, network, language, privacy }

class _SettingsPageState extends State<SettingsPage> {
  late bool? _background = widget.background;
  late bool? _portMapping = widget.portMapping;
  late bool? _linkPreviews = widget.linkPreviews;

  @override
  void didUpdateWidget(SettingsPage old) {
    super.didUpdateWidget(old);
    if (widget.portMapping != old.portMapping) {
      _portMapping = widget.portMapping;
    }
    if (widget.linkPreviews != old.linkPreviews) {
      _linkPreviews = widget.linkPreviews;
    }
  }

  bool _busy = false;
  bool _unavailable = false;

  String _themeSummary(AppLocalizations strings) {
    final parts = <String>[
      _themeModeName(widget.themeMode, strings),
      if (widget.onAccentChanged != null) _accentName(widget.accent, strings),
      if (widget.amoled && widget.themeMode != ThemeMode.light)
        strings.amoledMode,
      if (widget.reduceMotion) strings.reduceMotion,
    ];
    return parts.join(' · ');
  }

  String _notificationSummary(AppLocalizations strings) {
    final notifications = widget.notifications;
    if (notifications == null) return strings.backgroundMode;
    if (!notifications.enabled) return strings.disabled;
    return strings.enabled;
  }

  Future<void> _openSection(SettingsSection section) async {
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => SettingsPage(
          notifications: widget.notifications,
          background: _background,
          onBack: () => Navigator.of(context).pop(),
          onProfile: widget.onProfile,
          profileName: widget.profileName,
          profileAvatar: widget.profileAvatar,
          onErase: widget.onErase,
          onLock: widget.onLock,
          onBlocked: widget.onBlocked,
          linkPreviews: _linkPreviews,
          onLinkPreviewsChanged: (on) {
            // For when the section is opened again.
            _linkPreviews = on;
            widget.onLinkPreviewsChanged?.call(on);
          },
          onNetwork: widget.onNetwork,
          onYggdrasil: widget.onYggdrasil,
          onTor: widget.onTor,
          onTrackers: widget.onTrackers,
          onTraffic: widget.onTraffic,
          onStorage: widget.onStorage,
          onBackup: widget.onBackup,
          onMove: widget.onMove,
          onNetworkReset: widget.onNetworkReset,
          onNetworkDebugger: widget.onNetworkDebugger,
          portMapping: _portMapping,
          onPortMappingChanged: widget.onPortMappingChanged,
          updates: widget.updates,
          accent: widget.accent,
          onAccentChanged: widget.onAccentChanged,
          themeMode: widget.themeMode,
          onThemeModeChanged: widget.onThemeModeChanged,
          amoled: widget.amoled,
          onAmoledChanged: widget.onAmoledChanged,
          locale: widget.locale,
          onLocaleChanged: widget.onLocaleChanged,
          reduceMotion: widget.reduceMotion,
          onReduceMotionChanged: widget.onReduceMotionChanged,
          networkHints: widget.networkHints,
          onNetworkHintsChanged: widget.onNetworkHintsChanged,
          appIcons: widget.appIcons,
          section: section,
        ),
      ),
    );
  }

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
    final compact =
        MediaQuery.sizeOf(context).width < 380 ||
        MediaQuery.textScalerOf(context).scale(16) > 19;
    final page = Scaffold(
      appBar: AppBar(
        scrolledUnderElevation: 0,
        leading: IconButton(
          tooltip: MaterialLocalizations.of(context).backButtonTooltip,
          icon: const Icon(Icons.arrow_back_rounded),
          onPressed: widget.onBack,
        ),
        title: Text(switch (widget.section) {
          SettingsSection.appearance => strings.appearance,
          SettingsSection.messaging => strings.notifications,
          SettingsSection.network => strings.network,
          SettingsSection.language => strings.language,
          SettingsSection.privacy => strings.privacy,
          null => strings.settings,
        }),
      ),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 920),
            child: ListView(
              padding: EdgeInsets.fromLTRB(
                compact ? 12 : 20,
                16,
                compact ? 12 : 20,
                32,
              ),
              children: [
                if (widget.section == null && widget.onProfile != null) ...[
                  Card(
                    child: ListTile(
                      key: const ValueKey('settings-profile'),
                      minTileHeight: 76,
                      contentPadding: const EdgeInsets.symmetric(
                        horizontal: 20,
                        vertical: 8,
                      ),
                      leading: ProfileAvatar(
                        name: widget.profileName,
                        avatar: widget.profileAvatar,
                        radius: 28,
                      ),
                      title: Text(
                        widget.profileName.trim().isEmpty
                            ? strings.profileTitle
                            : widget.profileName.trim(),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.titleLarge
                            ?.copyWith(fontWeight: FontWeight.w700),
                      ),
                      subtitle: widget.profileName.trim().isEmpty
                          ? null
                          : Text(
                              strings.profileTitle,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                      trailing: const Icon(Icons.edit_outlined),
                      onTap: widget.onProfile,
                    ),
                  ),
                  const SizedBox(height: 16),
                ],
                if (widget.section == null &&
                    (widget.onAccentChanged != null ||
                        widget.onThemeModeChanged != null ||
                        widget.onAmoledChanged != null ||
                        widget.onReduceMotionChanged != null ||
                        widget.onNetworkHintsChanged != null ||
                        widget.appIcons != null)) ...[
                  Card(
                    clipBehavior: Clip.antiAlias,
                    child: ListTile(
                      key: const ValueKey('settings-appearance-category'),
                      leading: const _SettingsIcon(
                        icon: Icons.palette_outlined,
                        color: Color(0xff26a69a),
                      ),
                      title: Text(strings.appearance),
                      subtitle: Text(_themeSummary(strings)),
                      trailing: const Icon(Icons.chevron_right_rounded),
                      onTap: () => _openSection(SettingsSection.appearance),
                    ),
                  ),
                  const SizedBox(height: 16),
                ],
                if (widget.section == null &&
                    widget.onLocaleChanged != null) ...[
                  Card(
                    clipBehavior: Clip.antiAlias,
                    child: ListTile(
                      key: const ValueKey('settings-language-category'),
                      leading: const _SettingsIcon(
                        icon: Icons.language_rounded,
                        color: Color(0xff7e57c2),
                      ),
                      title: Text(strings.language),
                      subtitle: Text(_localeName(widget.locale)),
                      trailing: const Icon(Icons.chevron_right_rounded),
                      onTap: () => _openSection(SettingsSection.language),
                    ),
                  ),
                  const SizedBox(height: 16),
                ],
                if (widget.section == SettingsSection.language) ...[
                  Card(
                    clipBehavior: Clip.antiAlias,
                    child: Column(
                      children: [
                        for (final locale in const [
                          Locale('ru'),
                          Locale('en'),
                          Locale('de'),
                          Locale('es'),
                          Locale('fr'),
                          Locale('pt'),
                          Locale('tr'),
                        ])
                          ListTile(
                            key: ValueKey(
                              'settings-language-${locale.languageCode}',
                            ),
                            title: Text(_localeName(locale)),
                            trailing:
                                widget.locale.languageCode ==
                                    locale.languageCode
                                ? const Icon(Icons.check_rounded)
                                : null,
                            onTap: () {
                              widget.onLocaleChanged?.call(locale);
                              Navigator.of(context).pop();
                            },
                          ),
                      ],
                    ),
                  ),
                ],
                if (widget.section == SettingsSection.appearance) ...[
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
                            secondary: compact
                                ? null
                                : _SettingsIcon(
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
                            secondary: compact
                                ? null
                                : const _SettingsIcon(
                                    icon: Icons.motion_photos_off_outlined,
                                    color: Color(0xff42a5f5),
                                  ),
                            title: Text(strings.reduceMotion),
                            value: widget.reduceMotion,
                            onChanged: change,
                          ),
                        if (widget.appIcons case final icons?)
                          ListTile(
                            key: const ValueKey('settings-app-icon'),
                            leading: const _SettingsIcon(
                              icon: Icons.apps_rounded,
                              color: Color(0xffff7043),
                            ),
                            title: Text(strings.appIcon),
                            trailing: const Icon(Icons.chevron_right_rounded),
                            onTap: () => AppIconPage.open(context, icons),
                          ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 16),
                ],
                if (widget.section == null &&
                    (widget.onLock != null ||
                        widget.onBlocked != null ||
                        KeyboardPrivacyScope.of(context).supported)) ...[
                  Card(
                    child: Column(
                      children: [
                        ListTile(
                          key: const ValueKey('settings-privacy-category'),
                          leading: const _SettingsIcon(
                            icon: Icons.shield_outlined,
                            color: Color(0xff42a5f5),
                          ),
                          title: Text(strings.privacy),
                          trailing: const Icon(Icons.chevron_right_rounded),
                          onTap: () => _openSection(SettingsSection.privacy),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 16),
                ],
                if (widget.section == SettingsSection.privacy) ...[
                  Card(
                    clipBehavior: Clip.antiAlias,
                    child: Column(
                      children: [
                        if (KeyboardPrivacyScope.of(context).supported)
                          SwitchListTile(
                            key: const ValueKey('settings-incognito-keyboard'),
                            secondary: compact
                                ? null
                                : const _SettingsIcon(
                                    icon: Icons.keyboard_alt_outlined,
                                    color: Color(0xff26a69a),
                                  ),
                            title: Text(strings.incognitoKeyboard),
                            subtitle: Text(strings.incognitoKeyboardHint),
                            value: KeyboardPrivacyScope.of(context).enabled,
                            onChanged: KeyboardPrivacyScope.of(context)
                                .onChanged,
                          ),
                        if (widget.onLock case final onLock?)
                          _SettingsRow(
                            key: const ValueKey('settings-lock'),
                            icon: Icons.lock_outline_rounded,
                            iconColor: const Color(0xff42a5f5),
                            title: strings.lockSettings,
                            onTap: onLock,
                          ),
                        if (_linkPreviews case final previews?)
                          SwitchListTile(
                            key: const ValueKey('settings-link-previews'),
                            secondary: compact
                                ? null
                                : const _SettingsIcon(
                                    icon: Icons.link_rounded,
                                    color: Color(0xffab47bc),
                                  ),
                            title: Text(strings.linkPreviews),
                            subtitle: Text(strings.linkPreviewsHint),
                            value: previews,
                            onChanged: (on) {
                              setState(() => _linkPreviews = on);
                              widget.onLinkPreviewsChanged?.call(on);
                            },
                          ),
                        if (widget.onBlocked case final onBlocked?)
                          _SettingsRow(
                            key: const ValueKey('settings-blocked'),
                            icon: Icons.person_off_outlined,
                            iconColor: const Color(0xffef5350),
                            title: strings.blockedTitle,
                            onTap: onBlocked,
                          ),
                      ],
                    ),
                  ),
                ],
                if (widget.section == null &&
                    (widget.notifications != null ||
                        widget.background != null)) ...[
                  Card(
                    clipBehavior: Clip.antiAlias,
                    child: ListTile(
                      key: const ValueKey('settings-messaging-category'),
                      leading: const _SettingsIcon(
                        icon: Icons.notifications_outlined,
                        color: Color(0xffef5350),
                      ),
                      title: Text(strings.notifications),
                      subtitle: Text(_notificationSummary(strings)),
                      trailing: const Icon(Icons.chevron_right_rounded),
                      onTap: () => _openSection(SettingsSection.messaging),
                    ),
                  ),
                  const SizedBox(height: 16),
                ],
                if (widget.section == SettingsSection.messaging) ...[
                  Card(
                    clipBehavior: Clip.antiAlias,
                    child: Column(
                      children: [
                        if (widget.notifications case final notifications?) ...[
                          SwitchListTile(
                            key: const ValueKey('settings-notifications'),
                            secondary: compact
                                ? null
                                : const _SettingsIcon(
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
                            Builder(
                              builder: (context) {
                                final messenger = ScaffoldMessenger.of(context);
                                return SwitchListTile(
                                  key: const ValueKey(
                                    'settings-notification-text',
                                  ),
                                  title: Text(strings.notificationShowText),
                                  subtitle: Text(
                                    strings.notificationPrivacyHint,
                                  ),
                                  value: notifications.showMessageText,
                                  onChanged: (value) async {
                                    try {
                                      await notifications.setShowMessageText(
                                        value,
                                      );
                                    } catch (_) {
                                      if (!messenger.mounted) return;
                                      messenger.showSnackBar(
                                        SnackBar(
                                          content: Text(
                                            strings.notificationSettingsError,
                                          ),
                                        ),
                                      );
                                    }
                                    if (mounted) setState(() {});
                                  },
                                );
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
                            secondary: compact
                                ? null
                                : const _SettingsIcon(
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
                  const SizedBox(height: 16),
                ],
                if (widget.section == null &&
                    (widget.onYggdrasil != null ||
                        widget.onTor != null ||
                        widget.onNetworkDebugger != null)) ...[
                  _SectionLabel(title: strings.network),
                  Card(
                    clipBehavior: Clip.antiAlias,
                    child: Column(
                      children: [
                        if (widget.section == null &&
                            widget.onYggdrasil != null)
                          _SettingsRow(
                            key: const ValueKey('settings-yggdrasil'),
                            icon: Icons.device_hub_rounded,
                            iconColor: const Color(0xffab47bc),
                            title: peerRouteLabel(strings, PeerRoute.yggdrasil),
                            onTap: widget.onYggdrasil,
                          ),
                        if (widget.section == null && widget.onTor != null)
                          _SettingsRow(
                            key: const ValueKey('settings-tor'),
                            icon: Icons.security_rounded,
                            iconColor: const Color(0xff42a5f5),
                            title: peerRouteLabel(strings, PeerRoute.tor),
                            onTap: widget.onTor,
                          ),
                        if (widget.section == null &&
                            widget.onNetworkDebugger != null)
                          _SettingsRow(
                            key: const ValueKey('settings-network-debugger'),
                            icon: Icons.terminal_rounded,
                            iconColor: const Color(0xff00acc1),
                            title: strings.networkDebugger,
                            onTap: widget.onNetworkDebugger,
                          ),
                        if (widget.section != null &&
                            widget.onNetworkDebugger != null)
                          _SettingsRow(
                            key: const ValueKey('settings-network-debugger'),
                            icon: Icons.terminal_rounded,
                            iconColor: const Color(0xff00acc1),
                            title: strings.networkDebugger,
                            onTap: widget.onNetworkDebugger,
                          ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 16),
                ],
                if (widget.section == null &&
                    (widget.onNetwork != null ||
                        widget.portMapping != null ||
                        widget.onTrackers != null ||
                        widget.onTraffic != null ||
                        widget.onNetworkReset != null)) ...[
                  Card(
                    clipBehavior: Clip.antiAlias,
                    child: ListTile(
                      key: const ValueKey('settings-network-category'),
                      leading: const _SettingsIcon(
                        icon: Icons.hub_outlined,
                        color: Color(0xff26a69a),
                      ),
                      title: Text(strings.additionalNetworkSettings),
                      trailing: const Icon(Icons.chevron_right_rounded),
                      onTap: () => _openSection(SettingsSection.network),
                    ),
                  ),
                  const SizedBox(height: 16),
                ],
                if (widget.section == SettingsSection.network) ...[
                  Card(
                    clipBehavior: Clip.antiAlias,
                    child: Column(
                      children: [
                        if (widget.onNetworkHintsChanged case final change?)
                          SwitchListTile(
                            key: const ValueKey('settings-network-hints'),
                            secondary: compact
                                ? null
                                : const _SettingsIcon(
                                    icon: Icons.lightbulb_outline_rounded,
                                    color: Color(0xfff9a825),
                                  ),
                            title: Text(strings.networkHints),
                            subtitle: Text(strings.networkHintsHint),
                            value: widget.networkHints,
                            onChanged: change,
                          ),
                        if (widget.onNetwork case final open?)
                          _SettingsRow(
                            key: const ValueKey('settings-network'),
                            icon: Icons.hub_outlined,
                            iconColor: const Color(0xff26a69a),
                            title: strings.network,
                            subtitle: strings.networkSummary,
                            onTap: open,
                          ),
                        if (_portMapping case final mapping?)
                          SwitchListTile(
                            key: const ValueKey('settings-port-mapping'),
                            secondary: const _SettingsIcon(
                              icon: Icons.router_outlined,
                              color: Color(0xff66bb6a),
                            ),
                            title: Text(strings.networkMapping),
                            subtitle: Text(strings.networkMappingHint),
                            value: mapping,
                            onChanged: switch (widget.onPortMappingChanged) {
                              final changed? => (value) {
                                setState(() => _portMapping = value);
                                changed(value);
                              },
                              null => null,
                            },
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
                ],
                if (widget.section == null && widget.onSpeechPacks != null) ...[
                  const SizedBox(height: 16),
                  Card(
                    child: _SettingsRow(
                      key: const ValueKey('settings-speech'),
                      icon: Icons.record_voice_over_rounded,
                      iconColor: const Color(0xff00897b),
                      title: strings.speechTitle,
                      subtitle: strings.speechHint,
                      onTap: widget.onSpeechPacks,
                    ),
                  ),
                ],
                if (widget.section == null && widget.onStorage != null) ...[
                  const SizedBox(height: 16),
                  Card(
                    child: _SettingsRow(
                      key: const ValueKey('settings-storage'),
                      icon: Icons.storage_rounded,
                      iconColor: const Color(0xff8d6e63),
                      title: strings.storage,
                      subtitle: strings.storageHint,
                      onTap: widget.onStorage,
                    ),
                  ),
                ],
                if (widget.section == null && widget.onBackup != null) ...[
                  const SizedBox(height: 16),
                  Card(
                    child: _SettingsRow(
                      key: const ValueKey('settings-backup'),
                      icon: Icons.save_alt_rounded,
                      iconColor: const Color(0xff5c6bc0),
                      title: strings.backup,
                      subtitle: strings.backupHint,
                      onTap: widget.onBackup,
                    ),
                  ),
                ],
                if (widget.section == null && widget.onMove != null) ...[
                  const SizedBox(height: 16),
                  Card(
                    child: _SettingsRow(
                      key: const ValueKey('settings-move'),
                      icon: Icons.phonelink_rounded,
                      iconColor: const Color(0xff00897b),
                      title: strings.moveSend,
                      subtitle: strings.moveHint,
                      onTap: widget.onMove,
                    ),
                  ),
                ],
                if (widget.section == null && widget.updates != null) ...[
                  _SectionLabel(title: strings.updates),
                  Card(
                    child: _SettingsRow(
                      key: const ValueKey('settings-updates'),
                      icon: Icons.system_update_outlined,
                      iconColor: const Color(0xff26a69a),
                      title: strings.updates,
                      subtitle: widget.updates!.found == null
                          ? strings.updateVersion(appVersion)
                          : strings.updateFound(widget.updates!.found!.version),
                      onTap: () => UpdatePage.open(context, widget.updates!),
                    ),
                  ),
                ],
                if (widget.section == null && widget.onErase != null) ...[
                  const SizedBox(height: 16),
                  _SectionLabel(title: strings.destructiveActions),
                  Card(
                    child: _SettingsRow(
                      key: const ValueKey('settings-erase'),
                      icon: Icons.delete_outline_rounded,
                      title: strings.eraseProfile,
                      destructive: true,
                      onTap: () => _erase(widget.onErase!),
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
    return Theme(
      data: Theme.of(context).copyWith(
        cardTheme: Theme.of(context).cardTheme.copyWith(
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(18),
            side: BorderSide.none,
          ),
        ),
      ),
      child: ListTileTheme(
        data: const ListTileThemeData(
          minTileHeight: settingsRowHeight,
          minVerticalPadding: 8,
          visualDensity: VisualDensity.standard,
          contentPadding: EdgeInsets.symmetric(horizontal: 16),
        ),
        child: page,
      ),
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
      TwopchatAccent.rose => strings.accentRose,
      TwopchatAccent.coral => strings.accentCoral,
      TwopchatAccent.teal => strings.accentTeal,
      TwopchatAccent.indigo => strings.accentIndigo,
    };

String _localeName(Locale locale) => switch (locale.languageCode) {
  'ru' => 'Русский',
  'de' => 'Deutsch',
  'es' => 'Español',
  'fr' => 'Français',
  'pt' => 'Português',
  'tr' => 'Türkçe',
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
