import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';

import '../l10n/app_localizations.dart';
import '../media/media_files.dart';
import '../peer/peer_message_store.dart';
import 'messenger_hub.dart';

/// Files that were sent together, in one bubble.
class AlbumMessage extends StatelessWidget {
  const AlbumMessage({
    super.key,
    required this.hub,
    required this.peer,
    required this.parts,
    required this.online,
    required this.onAccept,
    required this.onOpen,
    required this.onActions,
  });

  final MessengerHub hub;
  final String peer;

  /// In their order.
  final List<PeerMessage> parts;
  final bool online;
  final VoidCallback onAccept;

  /// Shows one file with all it can do.
  final void Function(PeerMessage part) onOpen;
  final void Function(PeerMessage part) onActions;

  @override
  Widget build(BuildContext context) {
    final strings = AppLocalizations.of(context);
    final offered = parts.any((p) => p.file!.state == FileState.offered);
    final caption = parts
        .map((p) => p.file!.label)
        .where((label) => label.isNotEmpty)
        .firstOrNull;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Wrap(
          spacing: 4,
          runSpacing: 4,
          children: [
            for (final part in parts)
              _Part(
                key: ValueKey('${part.file!.meta}/${part.file!.state.name}'),
                hub: hub,
                peer: peer,
                part: part,
                onOpen: () => onOpen(part),
                onActions: () => onActions(part),
              ),
          ],
        ),
        if (caption != null && parts.every((p) => !p.file!.oneTime)) ...[
          const SizedBox(height: 6),
          Text(caption, style: Theme.of(context).textTheme.bodyLarge),
        ],
        if (offered)
          TextButton(
            key: const ValueKey('album-accept'),
            onPressed: online ? onAccept : null,
            child: Text('${strings.attachmentAccept} (${parts.length})'),
          ),
      ],
    );
  }
}

class _Part extends StatefulWidget {
  const _Part({
    super.key,
    required this.hub,
    required this.peer,
    required this.part,
    required this.onOpen,
    required this.onActions,
  });

  final MessengerHub hub;
  final String peer;
  final PeerMessage part;
  final VoidCallback onOpen;
  final VoidCallback onActions;

  @override
  State<_Part> createState() => _PartState();
}

class _PartState extends State<_Part> {
  late final Future<Uint8List?> _picture =
      MessengerHub.isPicture(widget.part.file!) && !widget.part.file!.oneTime
      ? widget.hub.picture(widget.peer, widget.part)
      : Future.value();
  late final Future<Uint8List?> _oneTimePreview =
      widget.part.file!.oneTime &&
          (widget.part.file!.state == FileState.ready ||
              widget.part.outgoing &&
                  (widget.part.file!.state == FileState.waiting ||
                      widget.part.file!.state == FileState.ready))
      ? widget.hub.previews.oneTime(
          widget.peer,
          widget.part.file!.meta,
          outgoing: widget.part.outgoing,
        )
      : Future.value();

  @override
  Widget build(BuildContext context) {
    final file = widget.part.file!;
    final video = isVideoName(file.name);
    final sealed = file.oneTime;
    final viewed = file.state == FileState.viewed;
    final strings = AppLocalizations.of(context);
    final available =
        file.state == FileState.ready ||
        widget.part.outgoing && file.state == FileState.waiting;
    final progress = widget.hub.fileProgress(widget.peer, widget.part.id);
    const side = 112.0;
    return Semantics(
      button: true,
      label: sealed
          ? viewed
                ? '${file.name}, ${strings.messageDeleted}'
                : '${file.name}, ${strings.attachmentViewOnce}'
          : file.name,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(10),
        child: SizedBox.square(
          dimension: side,
          child: Material(
            color: Theme.of(context).colorScheme.surfaceContainerHighest,
            child: InkWell(
              onTap: sealed && viewed ? null : widget.onOpen,
              onLongPress: sealed ? null : widget.onActions,
              onSecondaryTap: sealed ? null : widget.onActions,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  if (!sealed)
                    FutureBuilder(
                      future: _picture,
                      builder: (context, snapshot) => switch (snapshot.data) {
                        final bytes? => Image.memory(
                          bytes,
                          fit: BoxFit.cover,
                          cacheWidth:
                              (side *
                                      2 *
                                      MediaQuery.devicePixelRatioOf(context))
                                  .ceil(),
                          gaplessPlayback: true,
                          errorBuilder: (_, _, _) => _name(file.name),
                        ),
                        null => _name(file.name),
                      },
                    ),
                  if (video && (!sealed || !available))
                    const Center(
                      child: Icon(
                        Icons.play_circle_outline_rounded,
                        size: 40,
                        color: Colors.white,
                      ),
                    ),
                  if (sealed && !viewed)
                    FutureBuilder<Uint8List?>(
                      future: _oneTimePreview,
                      builder: (context, snapshot) => Stack(
                        fit: StackFit.expand,
                        children: [
                          if (snapshot.data case final bytes?)
                            ImageFiltered(
                              imageFilter: ui.ImageFilter.blur(
                                sigmaX: 18,
                                sigmaY: 18,
                              ),
                              child: Image.memory(bytes, fit: BoxFit.cover),
                            )
                          else
                            ColoredBox(
                              color: Theme.of(context)
                                  .colorScheme
                                  .surfaceContainerHighest,
                            ),
                          const Center(
                            child: Icon(Icons.visibility_outlined, size: 32),
                          ),
                        ],
                      ),
                    ),
                  if (sealed && viewed)
                    Center(
                      child: Text(
                        strings.messageDeleted,
                        textAlign: TextAlign.center,
                        style: Theme.of(context).textTheme.labelSmall,
                      ),
                    ),
                  if (file.state == FileState.receiving || progress != null)
                    Align(
                      alignment: Alignment.bottomCenter,
                      child: LinearProgressIndicator(value: progress),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _name(String name) => Padding(
    padding: const EdgeInsets.all(8),
    child: Column(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        const Icon(Icons.insert_drive_file_outlined),
        Text(
          name,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          textAlign: TextAlign.center,
          style: Theme.of(context).textTheme.bodySmall,
        ),
      ],
    ),
  );
}

/// The album that the message at [index] begins, for a list that is newest
/// first: its parts in order, null if it is not a part, and empty if it is
/// shown with a newer one.
List<PeerMessage>? albumAt(List<PeerMessage> messages, int index) {
  bool together(PeerMessage a, PeerMessage b) =>
      a.outgoing == b.outgoing && a.file?.album?.id == b.file?.album?.id;
  final message = messages[index];
  if (message.file?.album == null) return null;
  if (index > 0 && together(messages[index - 1], message)) return const [];
  var end = index + 1;
  while (end < messages.length && together(messages[end], message)) {
    end++;
  }
  return messages.sublist(index, end)
    ..sort((a, b) => a.file!.album!.index.compareTo(b.file!.album!.index));
}
