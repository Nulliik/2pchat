import 'package:material_ui/material_ui.dart';

import '../l10n/app_localizations.dart';
import '../keyboard_privacy.dart';
import 'blocked.dart';
import 'messenger_hub.dart';
import 'profile_dialog.dart';
import '../chat/haptics.dart';

/// Asks what to do with the request of a stranger who found the search
/// address: accept it under a name, decline it, or leave it open.
Future<void> answerContactRequest(
  BuildContext context,
  MessengerHub hub,
  String peer,
) async {
  final answer = await showDialog<String>(
    context: context,
    builder: (_) => _RequestDialog(hub: hub, peer: peer),
  );
  if (answer == null) return;
  if (answer.isEmpty) {
    await hub.declineRequest(peer);
  } else {
    await hub.acceptRequest(peer, answer);
    Haptics.done();
  }
}

class _RequestDialog extends StatefulWidget {
  const _RequestDialog({required this.hub, required this.peer});

  final MessengerHub hub;
  final String peer;

  @override
  State<_RequestDialog> createState() => _RequestDialogState();
}

class _RequestDialogState extends State<_RequestDialog> {
  final _name = TextEditingController();

  /// The stated name last put in the field; the user's own text is kept.
  String _offered = '';

  @override
  void initState() {
    super.initState();
    widget.hub.addListener(_offerName);
    _offerName();
  }

  @override
  void dispose() {
    widget.hub.removeListener(_offerName);
    _name.dispose();
    super.dispose();
  }

  void _offerName() {
    final stated = widget.hub.statedProfile(widget.peer).name;
    if (stated.isEmpty || stated == _offered || _name.text != _offered) return;
    _offered = stated;
    _name.text = stated;
  }

  void _accept() {
    final name = _name.text.trim();
    Navigator.pop(
      context,
      name.isEmpty ? '${widget.peer.substring(0, 12)}…' : name,
    );
  }

  @override
  Widget build(BuildContext context) {
    final strings = AppLocalizations.of(context);
    final theme = Theme.of(context);
    return AlertDialog(
      title: Text(strings.contactRequestFrom),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            ListenableBuilder(
              listenable: widget.hub,
              builder: (context, _) {
                final stated = widget.hub.statedProfile(widget.peer);
                if (stated.name.isEmpty && stated.avatar == null) {
                  return const SizedBox.shrink();
                }
                final avatar = stated.avatar;
                return Padding(
                  key: const ValueKey('request-stated'),
                  padding: const EdgeInsets.only(bottom: 12),
                  child: Row(
                    children: [
                      if (avatar == null)
                        const CircleAvatar(
                          radius: 24,
                          child: Icon(Icons.person_rounded),
                        )
                      else
                        ProfileAvatar(
                          radius: 24,
                          name: stated.name,
                          avatar: avatar,
                        ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            if (stated.name.isNotEmpty)
                              Text(
                                stated.name,
                                style: theme.textTheme.titleMedium,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                            Text(
                              strings.contactRequestStated,
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: theme.colorScheme.onSurfaceVariant,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                );
              },
            ),
            Text(strings.contactRequestHint),
            const SizedBox(height: 12),
            SelectableText(
              widget.peer,
              key: const ValueKey('request-fingerprint'),
              style: const TextStyle(fontFamily: 'monospace'),
            ),
            const SizedBox(height: 12),
            TextField(
              enableIMEPersonalizedLearning: !KeyboardPrivacyScope.of(context)
                  .enabled,
              key: const ValueKey('request-name'),
              controller: _name,
              maxLength: 48,
              decoration: InputDecoration(labelText: strings.contactName),
              onSubmitted: (_) => _accept(),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          key: const ValueKey('request-block'),
          onPressed: () async {
            await toggleBlocked(context, widget.hub, widget.peer);
            if (context.mounted && widget.hub.isBlocked(widget.peer)) {
              Navigator.pop(context);
            }
          },
          child: Text(strings.contactBlock),
        ),
        TextButton(
          key: const ValueKey('request-decline'),
          onPressed: () => Navigator.pop(context, ''),
          child: Text(strings.contactRequestDecline),
        ),
        FilledButton(
          key: const ValueKey('request-accept'),
          onPressed: _accept,
          child: Text(strings.contactRequestAccept),
        ),
      ],
    );
  }
}
