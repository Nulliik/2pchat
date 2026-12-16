import 'package:material_ui/material_ui.dart';

import '../l10n/app_localizations.dart';
import '../keyboard_privacy.dart';
import 'messenger_hub.dart';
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
    builder: (_) => _RequestDialog(peer: peer),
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
  const _RequestDialog({required this.peer});

  final String peer;

  @override
  State<_RequestDialog> createState() => _RequestDialogState();
}

class _RequestDialogState extends State<_RequestDialog> {
  final _name = TextEditingController();

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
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
    return AlertDialog(
      title: Text(strings.contactRequestFrom),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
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
