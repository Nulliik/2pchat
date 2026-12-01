import 'package:material_ui/material_ui.dart';

import '../l10n/app_localizations.dart';
import '../peer/peer_message_store.dart';
import 'contact_menu.dart';
import 'messenger_hub.dart';
import 'profile_dialog.dart';
import 'shared_items.dart';

Future<PeerMessage?> showContactDetails(
  BuildContext context, {
  required MessengerHub hub,
  required String peer,
}) => Navigator.of(context).push<PeerMessage>(
  MaterialPageRoute(
    builder: (_) => _ContactDetails(hub: hub, peer: peer),
  ),
);

class _ContactDetails extends StatelessWidget {
  const _ContactDetails({required this.hub, required this.peer});

  final MessengerHub hub;
  final String peer;

  @override
  Widget build(BuildContext context) {
    final strings = AppLocalizations.of(context);
    final thread = hub.thread(peer);
    final title = thread?.title ?? '${peer.substring(0, 12)}…';
    final profile = hub.shownProfile(peer);
    return DefaultTabController(
      length: SharedKind.values.length,
      child: Scaffold(
        appBar: AppBar(
          title: Text(strings.contactDetails),
          actions: [
            IconButton(
              key: const ValueKey('details-fingerprint'),
              tooltip: strings.contactFingerprint,
              onPressed: () => showFingerprint(context, hub, peer),
              icon: Icon(
                thread?.verified ?? false
                    ? Icons.verified_rounded
                    : Icons.fingerprint_rounded,
              ),
            ),
          ],
        ),
        body: SafeArea(
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 760),
              child: Column(
                children: [
                  ListTile(
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: 20,
                      vertical: 8,
                    ),
                    leading: ProfileAvatar(
                      name: title,
                      avatar: profile.avatar,
                      radius: 24,
                    ),
                    title: Text(title),
                    subtitle: profile.about.isEmpty
                        ? null
                        : Text(
                            profile.about,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                          ),
                  ),
                  TabBar(
                    tabs: [
                      Tab(text: strings.sharedMedia),
                      Tab(text: strings.sharedFiles),
                      Tab(text: strings.sharedLinks),
                    ],
                  ),
                  Expanded(
                    child: TabBarView(
                      children: [
                        for (final kind in SharedKind.values)
                          SharedItems(hub: hub, peer: peer, kind: kind),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
