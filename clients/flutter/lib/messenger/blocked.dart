import 'package:material_ui/material_ui.dart';

import '../l10n/app_localizations.dart';
import 'messenger_hub.dart';

/// Blocks [peer] once the user confirmed it, or lifts the block at once.
Future<void> toggleBlocked(
  BuildContext context,
  MessengerHub hub,
  String peer,
) async {
  final strings = AppLocalizations.of(context);
  final messenger = ScaffoldMessenger.of(context);
  final block = !hub.isBlocked(peer);
  if (block) {
    final sure = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(strings.contactBlock),
        content: Text(strings.contactBlockHint),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(strings.cancel),
          ),
          FilledButton(
            key: const ValueKey('contact-block-confirm'),
            onPressed: () => Navigator.pop(context, true),
            child: Text(strings.contactBlock),
          ),
        ],
      ),
    );
    if (sure != true) return;
  }
  try {
    await hub.setBlocked(peer, block);
  } catch (_) {
    messenger.showSnackBar(SnackBar(content: Text(strings.contactsError)));
  }
}

/// Stands in place of the composer.
class BlockedBar extends StatelessWidget {
  const BlockedBar({super.key, required this.hub, required this.peer});

  final MessengerHub hub;
  final String peer;

  @override
  Widget build(BuildContext context) {
    final strings = AppLocalizations.of(context);
    return ListTile(
      key: const ValueKey('contact-blocked'),
      leading: const Icon(Icons.person_off_outlined),
      title: Text(strings.contactBlocked),
      trailing: TextButton(
        key: const ValueKey('contact-unblock'),
        onPressed: () => toggleBlocked(context, hub, peer),
        child: Text(strings.contactUnblock),
      ),
    );
  }
}

/// Everyone the user blocked, also strangers and deleted contacts.
class BlockedPage extends StatelessWidget {
  const BlockedPage({super.key, required this.hub});

  final MessengerHub hub;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: hub,
    builder: (context, _) {
      final strings = AppLocalizations.of(context);
      final blocked = hub.blocked;
      return Scaffold(
        appBar: AppBar(title: Text(strings.blockedTitle)),
        body: blocked.isEmpty
            ? Center(child: Text(strings.blockedEmpty))
            : ListView(
                children: [
                  for (final peer in blocked)
                    ListTile(
                      key: ValueKey('blocked-$peer'),
                      leading: const Icon(Icons.person_off_outlined),
                      title: Text(
                        hub.thread(peer)?.title ?? '${peer.substring(0, 12)}…',
                      ),
                      trailing: TextButton(
                        onPressed: () => toggleBlocked(context, hub, peer),
                        child: Text(strings.contactUnblock),
                      ),
                    ),
                ],
              ),
      );
    },
  );
}
