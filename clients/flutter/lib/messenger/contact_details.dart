import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../engine/engine_service.dart';
import '../l10n/app_localizations.dart';
import '../peer/peer_message_store.dart';
import '../peer/peer_notifications.dart';
import 'contact_menu.dart';
import 'known_addresses.dart';
import 'messenger_hub.dart';
import 'presence_text.dart';
import 'profile_dialog.dart';
import 'shared_items.dart';

Future<PeerMessage?> showContactDetails(
  BuildContext context, {
  required MessengerHub hub,
  required String peer,
  PeerNotifications? notifications,
}) => Navigator.of(context).push<PeerMessage>(
  MaterialPageRoute(
    builder: (_) =>
        _ContactDetails(hub: hub, peer: peer, notifications: notifications),
  ),
);

class _ContactDetails extends StatelessWidget {
  const _ContactDetails({
    required this.hub,
    required this.peer,
    this.notifications,
  });

  final MessengerHub hub;
  final String peer;
  final PeerNotifications? notifications;

  @override
  Widget build(BuildContext context) {
    final strings = AppLocalizations.of(context);
    final thread = hub.thread(peer);
    final title = thread?.title ?? '${peer.substring(0, 12)}…';
    final profile = hub.shownProfile(peer);
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final presence = thread?.shownPresence ?? PeerPresence.offline;
    final address = hub.searchAddressFor(peer);
    return DefaultTabController(
      length: SharedKind.values.length,
      child: Scaffold(
        appBar: AppBar(
          title: Text(strings.contactDetails),
          actions: [
            ContactMenu(hub: hub, peer: peer, notifications: notifications),
          ],
        ),
        body: SafeArea(
          child: NestedScrollView(
            headerSliverBuilder: (context, innerBoxIsScrolled) => [
              SliverToBoxAdapter(
                child: Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 760),
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(16, 8, 16, 6),
                      child: Column(
                        children: [
                          Container(
                            width: double.infinity,
                            padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
                            decoration: BoxDecoration(
                              color: colors.surfaceContainerLow,
                              borderRadius: BorderRadius.circular(28),
                              border: Border.all(color: colors.outlineVariant),
                            ),
                            child: Column(
                              children: [
                                ProfileAvatar(
                                  name: title,
                                  avatar: profile.avatar,
                                  radius: 36,
                                ),
                                const SizedBox(height: 8),
                                Text(
                                  title,
                                  textAlign: TextAlign.center,
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: theme.textTheme.headlineSmall
                                      ?.copyWith(fontWeight: FontWeight.w700),
                                ),
                                const SizedBox(height: 6),
                                Text(
                                  presenceText(
                                    context,
                                    presence: presence,
                                    typing: thread?.typing ?? false,
                                    lastSeen: hub.engine.peer(peer)?.lastSeen,
                                  ),
                                  style: theme.textTheme.titleMedium?.copyWith(
                                    color: colors.onSurfaceVariant,
                                  ),
                                ),
                                const SizedBox(height: 6),
                                Wrap(
                                  alignment: WrapAlignment.center,
                                  spacing: 24,
                                  runSpacing: 12,
                                  children: [
                                    _ProfileAction(
                                      icon: Icons.chat_bubble_outline_rounded,
                                      label: strings.peerSend,
                                      onPressed: () => Navigator.pop(context),
                                    ),
                                    _ProfileAction(
                                      icon: hub.isMuted(peer)
                                          ? Icons.notifications_active_outlined
                                          : Icons.notifications_off_outlined,
                                      label: hub.isMuted(peer)
                                          ? strings.contactUnmute
                                          : strings.contactMute,
                                      onPressed: () => hub.setMuted(
                                        peer,
                                        !hub.isMuted(peer),
                                      ),
                                    ),
                                  ],
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(height: 8),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 14,
                              vertical: 10,
                            ),
                            decoration: BoxDecoration(
                              color: colors.surfaceContainerLow,
                              borderRadius: BorderRadius.circular(28),
                              border: Border.all(color: colors.outlineVariant),
                            ),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  strings.profileInformation,
                                  style: theme.textTheme.titleLarge?.copyWith(
                                    color: colors.primary,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                                if (address != null) ...[
                                  const SizedBox(height: 10),
                                  _InfoLine(
                                    label: strings.searchAddressTitle,
                                    value: address,
                                    trailing: IconButton(
                                      tooltip: MaterialLocalizations.of(context)
                                          .copyButtonLabel,
                                      onPressed: () => Clipboard.setData(
                                        ClipboardData(text: address),
                                      ),
                                      icon: const Icon(Icons.copy_rounded),
                                    ),
                                  ),
                                ],
                                if (profile.about.isNotEmpty) ...[
                                  const Divider(height: 16),
                                  _InfoLine(
                                    label: strings.profileAbout,
                                    value: profile.about,
                                  ),
                                ],
                                const Divider(height: 16),
                                Row(
                                  crossAxisAlignment: CrossAxisAlignment.center,
                                  children: [
                                    Icon(
                                      thread?.verified ?? false
                                          ? Icons.verified_user_rounded
                                          : Icons.fingerprint_rounded,
                                      color: thread?.verified ?? false
                                          ? Colors.green.shade600
                                          : colors.onSurfaceVariant,
                                      size: 28,
                                    ),
                                    const SizedBox(width: 14),
                                    Expanded(
                                      child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: [
                                          Text(strings.contactFingerprint),
                                          const SizedBox(height: 4),
                                          Text(
                                            thread?.verified ?? false
                                                ? strings.contactVerified
                                                : strings.contactNotVerified,
                                            style: theme.textTheme.titleMedium
                                                ?.copyWith(
                                                  fontWeight: FontWeight.w600,
                                                ),
                                          ),
                                        ],
                                      ),
                                    ),
                                    IconButton(
                                      key: const ValueKey(
                                        'details-fingerprint',
                                      ),
                                      tooltip: strings.contactFingerprint,
                                      onPressed: () =>
                                          showFingerprint(context, hub, peer),
                                      icon: const Icon(
                                        Icons.chevron_right_rounded,
                                      ),
                                    ),
                                  ],
                                ),
                                ListenableBuilder(
                                  listenable: hub,
                                  builder: (context, _) => KnownAddresses(
                                    endpoints: hub.knownAddresses(peer),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
              SliverPersistentHeader(
                pinned: true,
                delegate: _ContactTabsDelegate(
                  color: colors.surfaceContainerLow,
                  tabBar: TabBar(
                    isScrollable: true,
                    tabAlignment: TabAlignment.center,
                    labelPadding: const EdgeInsets.symmetric(horizontal: 14),
                    indicatorSize: TabBarIndicatorSize.label,
                    tabs: [
                      Tab(text: strings.sharedMedia),
                      Tab(text: strings.sharedFiles),
                      Tab(text: strings.sharedLinks),
                      Tab(text: strings.sharedVoice),
                    ],
                  ),
                ),
              ),
            ],
            body: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 760),
                child: TabBarView(
                  children: [
                    for (final kind in SharedKind.values)
                      SharedItems(hub: hub, peer: peer, kind: kind),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _ContactTabsDelegate extends SliverPersistentHeaderDelegate {
  const _ContactTabsDelegate({required this.color, required this.tabBar});

  final Color color;
  final TabBar tabBar;

  @override
  double get minExtent => tabBar.preferredSize.height;

  @override
  double get maxExtent => tabBar.preferredSize.height;

  @override
  Widget build(
    BuildContext context,
    double shrinkOffset,
    bool overlapsContent,
  ) => Material(color: color, child: tabBar);

  @override
  bool shouldRebuild(covariant _ContactTabsDelegate oldDelegate) =>
      color != oldDelegate.color || tabBar != oldDelegate.tabBar;
}

class _ProfileAction extends StatelessWidget {
  const _ProfileAction({
    required this.icon,
    required this.label,
    required this.onPressed,
  });

  final IconData icon;
  final String label;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) => SizedBox(
    width: 118,
    child: Column(
      children: [
        IconButton.filledTonal(onPressed: onPressed, icon: Icon(icon)),
        const SizedBox(height: 4),
        Text(label, textAlign: TextAlign.center, maxLines: 2),
      ],
    ),
  );
}

class _InfoLine extends StatelessWidget {
  const _InfoLine({required this.label, required this.value, this.trailing});

  final String label;
  final String value;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                label,
                style: theme.textTheme.bodyLarge?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 8),
              SelectableText(value, style: theme.textTheme.titleMedium),
            ],
          ),
        ),
        ?trailing,
      ],
    );
  }
}
