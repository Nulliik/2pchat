import 'package:material_ui/material_ui.dart';

import '../l10n/app_localizations.dart';
import 'peer_attachment.dart';

class PeerAttachmentTile extends StatelessWidget {
  const PeerAttachmentTile({
    super.key,
    required this.file,
    required this.outgoing,
    required this.online,
    required this.busy,
    required this.onAccept,
    required this.onCancel,
    required this.onSave,
    required this.onDiscard,
  });

  final PeerAttachment file;
  final bool outgoing;
  final bool online;
  final bool busy;
  final VoidCallback onAccept;
  final VoidCallback onCancel;
  final VoidCallback onSave;
  final VoidCallback onDiscard;

  @override
  Widget build(BuildContext context) {
    final strings = AppLocalizations.of(context);
    final status = switch (file.phase) {
      AttachmentPhase.offered =>
        outgoing ? strings.attachmentAwaiting : strings.attachmentIncoming,
      AttachmentPhase.active =>
        outgoing ? strings.attachmentSending : strings.attachmentReceiving,
      AttachmentPhase.ready => strings.attachmentReady,
      AttachmentPhase.done => strings.messageDelivered,
      AttachmentPhase.ended => strings.attachmentEnded,
    };
    final enabled = !busy;
    final pending =
        file.phase == AttachmentPhase.offered ||
        file.phase == AttachmentPhase.active;
    final active = file.phase == AttachmentPhase.active;
    final bytes = MaterialLocalizations.of(context).formatDecimal(file.size);
    return Card(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 8, 8, 8),
        child: Row(
          children: [
            const Icon(Icons.insert_drive_file_outlined),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(file.name, maxLines: 1, overflow: TextOverflow.ellipsis),
                  Text('$status · $bytes B'),
                  if (active) ...[
                    const SizedBox(height: 4),
                    LinearProgressIndicator(
                      value: file.transferred / file.size,
                      semanticsLabel: status,
                    ),
                  ],
                ],
              ),
            ),
            if (!outgoing && file.phase == AttachmentPhase.offered)
              TextButton(
                onPressed: enabled && online ? onAccept : null,
                child: Text(strings.attachmentAccept),
              ),
            if (file.phase == AttachmentPhase.ready)
              TextButton(
                onPressed: enabled ? onSave : null,
                child: Text(strings.attachmentSave),
              ),
            IconButton(
              tooltip: pending ? strings.cancel : strings.attachmentDismiss,
              onPressed: !enabled
                  ? null
                  : pending
                  ? online
                        ? onCancel
                        : null
                  : onDiscard,
              icon: const Icon(Icons.close_rounded),
            ),
          ],
        ),
      ),
    );
  }
}
