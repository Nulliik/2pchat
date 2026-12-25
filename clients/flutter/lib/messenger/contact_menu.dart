import 'package:material_ui/material_ui.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../engine/engine_service.dart';
import '../l10n/app_localizations.dart';
import '../keyboard_privacy.dart';
import '../peer/peer_notifications.dart';
import '../peer/peer_route_labels.dart';
import '../peer/peer_routes.dart';
import '../wallpaper/wallpaper_page.dart';
import 'blocked.dart';
import 'messenger_hub.dart';
import 'network_state.dart';
import 'profile_dialog.dart';

/// Rename, fingerprint, clearing and deletion for one conversation.
class ContactMenu extends StatelessWidget {
  const ContactMenu({
    super.key,
    required this.hub,
    required this.peer,
    this.notifications,
  });

  final MessengerHub hub;
  final String peer;
  final PeerNotifications? notifications;

  @override
  Widget build(BuildContext context) {
    final notifications = this.notifications;
    if (notifications == null) return _menu(context, null);
    return ListenableBuilder(
      listenable: notifications,
      builder: (context, _) => _menu(context, notifications),
    );
  }

  Widget _menu(BuildContext context, PeerNotifications? notifications) {
    final strings = AppLocalizations.of(context);
    final saved = hub.thread(peer)?.saved ?? false;
    final conversation = PeerNotifications.peerConversation(peer);
    final showText = notifications?.showMessageTextFor(conversation) ?? false;
    return MenuAnchor(
      builder: (context, menu, _) => IconButton(
        key: const ValueKey('contact-menu'),
        tooltip: strings.contactMenu,
        onPressed: menu.open,
        icon: const Icon(Icons.more_vert_rounded),
      ),
      menuChildren: [
        if (saved)
          MenuItemButton(
            leadingIcon: const Icon(Icons.drive_file_rename_outline_rounded),
            onPressed: () => _rename(context),
            child: Text(strings.contactRename),
          ),
        if (saved)
          MenuItemButton(
            key: const ValueKey('contact-wallpaper'),
            leadingIcon: const Icon(Icons.wallpaper_outlined),
            onPressed: () => Navigator.push<void>(
              context,
              MaterialPageRoute(
                builder: (_) =>
                    WallpaperPage(wallpapers: hub.wallpapers, peer: peer),
              ),
            ),
            child: Text(strings.wallpaper),
          ),
        if (saved)
          MenuItemButton(
            key: const ValueKey('contact-route'),
            leadingIcon: const Icon(Icons.hub_outlined),
            onPressed: () => showContactRoute(context, hub, peer),
            child: Text(strings.contactRoute),
          ),
        if (saved)
          MenuItemButton(
            key: const ValueKey('contact-network'),
            leadingIcon: const Icon(Icons.network_check_rounded),
            onPressed: () => showNetworkState(context, hub, peer),
            child: Text(strings.networkState),
          ),
        MenuItemButton(
          leadingIcon: Icon(
            hub.isMuted(peer)
                ? Icons.notifications_active_outlined
                : Icons.notifications_off_outlined,
          ),
          onPressed: () => hub.setMuted(peer, !hub.isMuted(peer)),
          child: Text(
            hub.isMuted(peer) ? strings.contactUnmute : strings.contactMute,
          ),
        ),
        if (notifications != null)
          MenuItemButton(
            key: const ValueKey('contact-notification-preview'),
            leadingIcon: Icon(
              showText
                  ? Icons.visibility_off_outlined
                  : Icons.visibility_outlined,
            ),
            onPressed: () => _setPreview(context, notifications, !showText),
            child: Text(
              showText
                  ? strings.notificationHideText
                  : strings.notificationShowText,
            ),
          ),
        if (saved)
          MenuItemButton(
            leadingIcon: Icon(
              hub.asksNotToForward(peer)
                  ? Icons.forward_to_inbox_outlined
                  : Icons.block_outlined,
            ),
            onPressed: () =>
                hub.askNotToForward(peer, !hub.asksNotToForward(peer)),
            child: Text(
              hub.asksNotToForward(peer)
                  ? strings.contactAllowForward
                  : strings.contactForbidForward,
            ),
          ),
        MenuItemButton(
          leadingIcon: const Icon(Icons.fingerprint_rounded),
          onPressed: () => showFingerprint(context, hub, peer),
          child: Text(strings.contactFingerprint),
        ),
        MenuItemButton(
          key: const ValueKey('contact-block'),
          leadingIcon: Icon(
            hub.isBlocked(peer)
                ? Icons.person_outline_rounded
                : Icons.person_off_outlined,
          ),
          onPressed: () => toggleBlocked(context, hub, peer),
          child: Text(
            hub.isBlocked(peer) ? strings.contactUnblock : strings.contactBlock,
          ),
        ),
        MenuItemButton(
          leadingIcon: const Icon(Icons.delete_sweep_outlined),
          onPressed: () => _confirm(
            context,
            strings.contactClear,
            strings.contactClearHint,
            () => hub.clearHistory(peer),
          ),
          child: Text(strings.contactClear),
        ),
        if (saved)
          MenuItemButton(
            leadingIcon: const Icon(Icons.person_remove_outlined),
            onPressed: () => _confirm(
              context,
              strings.contactRemove,
              strings.contactRemoveHint,
              () => hub.removeContact(peer),
            ),
            child: Text(strings.contactRemove),
          ),
      ],
    );
  }

  Future<void> _setPreview(
    BuildContext context,
    PeerNotifications notifications,
    bool show,
  ) async {
    try {
      await notifications.setShowMessageTextFor(
        PeerNotifications.peerConversation(peer),
        show,
      );
    } catch (_) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              AppLocalizations.of(context).notificationSettingsError,
            ),
          ),
        );
      }
    }
  }

  Future<void> _rename(BuildContext context) async {
    final strings = AppLocalizations.of(context);
    final messenger = ScaffoldMessenger.of(context);
    final name = await showDialog<String>(
      context: context,
      builder: (_) => _RenameDialog(current: hub.thread(peer)?.title ?? ''),
    );
    if (name == null) return;
    try {
      await hub.renameContact(peer, name);
    } catch (_) {
      messenger.showSnackBar(SnackBar(content: Text(strings.contactsError)));
    }
  }

  Future<void> _confirm(
    BuildContext context,
    String action,
    String hint,
    Future<void> Function() run,
  ) async {
    final strings = AppLocalizations.of(context);
    final messenger = ScaffoldMessenger.of(context);
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(action),
        content: Text(hint),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(strings.cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(action),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    try {
      await run();
    } on HistoryClearException {
      messenger.showSnackBar(
        SnackBar(content: Text(strings.historyClearPartialError)),
      );
    } catch (_) {
      messenger.showSnackBar(SnackBar(content: Text(strings.contactsError)));
    }
  }
}

class _RenameDialog extends StatefulWidget {
  const _RenameDialog({required this.current});

  final String current;

  @override
  State<_RenameDialog> createState() => _RenameDialogState();
}

class _RenameDialogState extends State<_RenameDialog> {
  late final _name = TextEditingController(text: widget.current);

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  void _submit() {
    final name = _name.text.trim();
    if (name.isNotEmpty) Navigator.pop(context, name);
  }

  @override
  Widget build(BuildContext context) {
    final strings = AppLocalizations.of(context);
    return AlertDialog(
      title: Text(strings.contactRename),
      content: TextField(
        enableIMEPersonalizedLearning: !KeyboardPrivacyScope.of(context)
            .enabled,
        key: const ValueKey('contact-rename'),
        controller: _name,
        autofocus: true,
        maxLength: 48,
        decoration: InputDecoration(labelText: strings.contactName),
        onSubmitted: (_) => _submit(),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(strings.cancel),
        ),
        FilledButton(onPressed: _submit, child: Text(strings.contactRename)),
      ],
    );
  }
}

/// Lets the user choose over which route a contact is reached.
Future<void> showContactRoute(
  BuildContext context,
  MessengerHub hub,
  String peer,
) => showDialog<void>(
  context: context,
  builder: (_) => _ContactRoute(hub: hub, peer: peer),
);

class _ContactRoute extends StatelessWidget {
  const _ContactRoute({required this.hub, required this.peer});

  final MessengerHub hub;
  final String peer;

  Future<void> _set(BuildContext context, PeerRoute? only) async {
    final messenger = ScaffoldMessenger.of(context);
    final strings = AppLocalizations.of(context);
    try {
      await hub.setContactOnly(peer, only);
    } catch (_) {
      messenger.showSnackBar(SnackBar(content: Text(strings.contactsError)));
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([hub, hub.network]),
    builder: (context, _) {
      final strings = AppLocalizations.of(context);
      final theme = Theme.of(context);
      final only = hub.contactOnly(peer);
      final missing = hub.missingRoute(peer);
      final status = hub.engine.peer(peer);
      final route = status?.presence == PeerPresence.online
          ? status?.route
          : null;
      return AlertDialog(
        title: Text(strings.contactRoute),
        scrollable: true,
        contentPadding: const EdgeInsets.fromLTRB(8, 16, 8, 0),
        content: RadioGroup<PeerRoute?>(
          groupValue: only,
          onChanged: (value) => _set(context, value),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              RadioListTile<PeerRoute?>(
                key: const ValueKey('contact-route-auto'),
                value: null,
                title: Text(strings.contactRouteAuto),
                subtitle: Text(strings.contactRouteAutoHint),
              ),
              for (final (route, hint) in [
                (PeerRoute.direct, strings.networkDirectHint),
                (PeerRoute.yggdrasil, strings.contactRouteMeshHint),
                (PeerRoute.tor, strings.networkTorHint),
              ])
                RadioListTile<PeerRoute?>(
                  key: ValueKey('contact-route-${route.name}'),
                  value: route,
                  title: Text(
                    strings.contactRouteOnly(peerRouteLabel(strings, route)),
                  ),
                  subtitle: Text(hint),
                ),
              Padding(
                padding: const EdgeInsets.all(16),
                child: Text(
                  missing != null
                      ? strings.contactRouteMissing(
                          peerRouteLabel(strings, missing),
                        )
                      : route != null
                      ? strings.contactRouteNow(peerRouteLabel(strings, route))
                      : strings.contactRouteStrict,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: missing == null ? null : theme.colorScheme.error,
                  ),
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(MaterialLocalizations.of(context).closeButtonLabel),
          ),
        ],
      );
    },
  );
}

/// Shows both fingerprints. [answering] a contact that asked, the user says
/// whether they are right.
Future<void> showFingerprint(
  BuildContext context,
  MessengerHub hub,
  String peer, {
  bool answering = false,
}) => showDialog<void>(
  context: context,
  builder: (_) => _Fingerprint(hub: hub, peer: peer, answering: answering),
);

class _Fingerprint extends StatelessWidget {
  const _Fingerprint({
    required this.hub,
    required this.peer,
    required this.answering,
  });

  final MessengerHub hub;
  final String peer;
  final bool answering;

  Future<void> _run(BuildContext context, Future<void> Function() run) async {
    final messenger = ScaffoldMessenger.of(context);
    final strings = AppLocalizations.of(context);
    Navigator.pop(context);
    try {
      await run();
    } catch (_) {
      messenger.showSnackBar(SnackBar(content: Text(strings.verifyOffline)));
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: hub,
    builder: (context, _) {
      final strings = AppLocalizations.of(context);
      final theme = Theme.of(context);
      final shown = hub.shownProfile(peer);
      final verified = hub.isVerified(peer);
      final thread = hub.thread(peer);
      final saved = thread?.saved ?? false;
      return AlertDialog(
        title: Text(strings.peerRemoteFingerprint),
        scrollable: true,
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (!shown.isEmpty) ...[
              Row(
                children: [
                  ProfileAvatar(
                    name: shown.name,
                    avatar: shown.avatar,
                    radius: 28,
                  ),
                  const SizedBox(width: 12),
                  Expanded(child: Text(shown.name)),
                ],
              ),
              if (shown.about.isNotEmpty) ...[
                const SizedBox(height: 8),
                Text(shown.about),
              ],
              const SizedBox(height: 16),
            ],
            SelectableText(peer),
            const SizedBox(height: 16),
            Text(strings.verifyOwn, style: theme.textTheme.labelLarge),
            SelectableText(hub.fingerprint),
            const SizedBox(height: 12),
            Center(
              child: SizedBox.square(
                dimension: 200,
                child: QrImageView(
                  data: hub.fingerprint,
                  padding: const EdgeInsets.all(12),
                  backgroundColor: Colors.white,
                  semanticsLabel: strings.verifyQrLabel,
                ),
              ),
            ),
            const SizedBox(height: 8),
            Text(strings.verifyCode, style: theme.textTheme.labelLarge),
            SelectableText(
              hub.verificationCode(peer),
              key: const ValueKey('fingerprint-safety-code'),
              style: theme.textTheme.titleMedium?.copyWith(
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
            FutureBuilder<bool>(
              future: hub.identityHistoryWarning(peer),
              builder: (context, snapshot) => snapshot.data == true
                  ? Padding(
                      padding: const EdgeInsets.only(top: 12),
                      child: Text(
                        strings.verifyIdentityChanged,
                        style: TextStyle(color: theme.colorScheme.error),
                      ),
                    )
                  : const SizedBox.shrink(),
            ),
            const SizedBox(height: 16),
            Text(strings.verifyHint),
            if (saved && !answering)
              SwitchListTile(
                key: const ValueKey('verify-mark'),
                contentPadding: EdgeInsets.zero,
                value: verified,
                title: Text(verified ? strings.verified : strings.verifyMark),
                onChanged: (value) => hub.setVerified(peer, value),
              ),
            if (verified)
              Semantics(
                liveRegion: true,
                child: Text(
                  strings.verifyPersonallyVerified,
                  style: theme.textTheme.bodyMedium,
                ),
              ),
          ],
        ),
        actions: answering
            ? [
                TextButton(
                  key: const ValueKey('verify-no'),
                  onPressed: () => _run(
                    context,
                    () => hub.answerVerification(peer, right: false),
                  ),
                  child: Text(strings.verifyDiffers),
                ),
                FilledButton(
                  key: const ValueKey('verify-yes'),
                  onPressed: () => _run(
                    context,
                    () => hub.answerVerification(peer, right: true),
                  ),
                  child: Text(strings.verifySame),
                ),
              ]
            : [
                if (saved && thread?.presence == PeerPresence.online)
                  TextButton(
                    key: const ValueKey('verify-ask'),
                    onPressed: () =>
                        _run(context, () => hub.askVerification(peer)),
                    child: Text(strings.verifyAsk),
                  ),
                TextButton(
                  onPressed: () => Navigator.pop(context),
                  child: Text(
                    MaterialLocalizations.of(context).closeButtonLabel,
                  ),
                ),
              ],
      );
    },
  );
}
