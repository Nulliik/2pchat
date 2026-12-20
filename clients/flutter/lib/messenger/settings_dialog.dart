import 'package:material_ui/material_ui.dart';

import '../l10n/app_localizations.dart';
import '../peer/peer_notifications.dart';
import '../update/update_page.dart';
import '../update/update_service.dart';
import 'background_mode.dart';

/// Application settings: message notifications and, where [background] is not
/// null, receiving messages without an open window.
class SettingsDialog extends StatefulWidget {
  const SettingsDialog({
    super.key,
    required this.notifications,
    required this.background,
    this.onProfile,
    this.onErase,
    this.onLock,
    this.onNetwork,
    this.updates,
  });

  /// Null when messages are not available.
  final PeerNotifications? notifications;
  final bool? background;
  final VoidCallback? onProfile;

  /// Opens the settings of the network.
  final VoidCallback? onNetwork;

  /// Null when the application cannot look for new versions.
  final UpdateService? updates;

  /// Opens the settings of the application lock.
  final VoidCallback? onLock;

  /// Called after the user confirmed to erase the profile.
  final VoidCallback? onErase;

  @override
  State<SettingsDialog> createState() => _SettingsDialogState();
}

class _SettingsDialogState extends State<SettingsDialog> {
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
    } catch (_) {
      // The preference keeps its previous value.
    }
    if (!mounted) return;
    setState(() {
      _busy = false;
      _unavailable = !changed;
    });
  }

  Future<void> _setBackground(bool value) async {
    await BackgroundMode.setEnabled(value);
    if (mounted) setState(() => _background = value);
  }

  Future<void> _erase(VoidCallback erase) async {
    final strings = AppLocalizations.of(context);
    final colors = Theme.of(context).colorScheme;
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
            style: FilledButton.styleFrom(
              backgroundColor: colors.error,
              foregroundColor: colors.onError,
            ),
            onPressed: () => Navigator.pop(context, true),
            child: Text(strings.eraseProfileConfirm),
          ),
        ],
      ),
    );
    if (sure != true || !mounted) return;
    Navigator.pop(context);
    erase();
  }

  @override
  Widget build(BuildContext context) {
    final strings = AppLocalizations.of(context);
    final background = _background;
    return AlertDialog(
      title: Text(strings.settings),
      scrollable: true,
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (widget.onProfile case final open?)
            ListTile(
              key: const ValueKey('settings-profile'),
              contentPadding: EdgeInsets.zero,
              title: Text(strings.profileTitle),
              trailing: const Icon(Icons.chevron_right_rounded),
              onTap: open,
            ),
          if (widget.notifications case final notifications?) ...[
            SwitchListTile(
              key: const ValueKey('settings-notifications'),
              contentPadding: EdgeInsets.zero,
              value: notifications.enabled,
              title: Text(strings.notifications),
              subtitle: _unavailable
                  ? Text(strings.notificationUnavailable)
                  : null,
              onChanged: _busy
                  ? null
                  : (value) => _setNotifications(notifications, value),
            ),
            if (notifications.enabled) ...[
              Builder(
                builder: (context) {
                  final messenger = ScaffoldMessenger.of(context);
                  return SwitchListTile(
                    key: const ValueKey('settings-notification-text'),
                    contentPadding: EdgeInsets.zero,
                    value: notifications.showMessageText,
                    title: Text(strings.notificationShowText),
                    onChanged: (value) async {
                      try {
                        await notifications.setShowMessageText(value);
                      } catch (_) {
                        if (!messenger.mounted) return;
                        messenger.showSnackBar(
                          SnackBar(
                            content: Text(strings.notificationSettingsError),
                          ),
                        );
                      }
                      if (mounted) setState(() {});
                    },
                  );
                },
              ),
              SwitchListTile(
                key: const ValueKey('settings-notification-reply'),
                contentPadding: EdgeInsets.zero,
                value: notifications.quickReply,
                title: Text(strings.notificationQuickReply),
                onChanged: (value) async {
                  await notifications.setQuickReply(value);
                  if (mounted) setState(() {});
                },
              ),
            ],
          ],
          if (background != null)
            SwitchListTile(
              key: const ValueKey('settings-background'),
              contentPadding: EdgeInsets.zero,
              value: background,
              title: Text(strings.backgroundMode),
              subtitle: Text(strings.backgroundModeHint),
              onChanged: _setBackground,
            ),
          if (widget.onNetwork case final open?)
            ListTile(
              key: const ValueKey('settings-network'),
              contentPadding: EdgeInsets.zero,
              title: Text(strings.network),
              subtitle: Text(strings.networkSummary),
              trailing: const Icon(Icons.chevron_right_rounded),
              onTap: open,
            ),
          if (widget.onLock case final open?)
            ListTile(
              key: const ValueKey('settings-lock'),
              contentPadding: EdgeInsets.zero,
              title: Text(strings.lockSettings),
              trailing: const Icon(Icons.chevron_right_rounded),
              onTap: open,
            ),
          if (widget.updates case final updates?)
            ListTile(
              key: const ValueKey('settings-updates'),
              contentPadding: EdgeInsets.zero,
              title: Text(strings.updates),
              subtitle: Text(
                updates.found == null
                    ? strings.updateVersion(appVersion)
                    : strings.updateFound(updates.found!.version),
              ),
              trailing: const Icon(Icons.chevron_right_rounded),
              onTap: () => UpdatePage.open(context, updates),
            ),
          if (widget.onErase case final erase?)
            ListTile(
              key: const ValueKey('settings-erase'),
              contentPadding: EdgeInsets.zero,
              textColor: Theme.of(context).colorScheme.error,
              title: Text(strings.eraseProfile),
              onTap: () => _erase(erase),
            ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(MaterialLocalizations.of(context).closeButtonLabel),
        ),
      ],
    );
  }
}
