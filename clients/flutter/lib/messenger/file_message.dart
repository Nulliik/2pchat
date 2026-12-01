import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';

import '../l10n/app_localizations.dart';
import '../peer/peer_message_store.dart';

/// A file inside a message bubble.
class FileMessage extends StatelessWidget {
  const FileMessage({
    super.key,
    required this.file,
    required this.outgoing,
    required this.online,
    required this.progress,
    required this.onAccept,
    required this.onCancel,
    required this.onSave,
    this.picture,
    this.onInstall,
    this.media,
    this.compact = false,
  });

  final PeerFile file;
  final bool outgoing;
  final bool online;
  final double? progress;
  final VoidCallback onAccept;
  final VoidCallback onCancel;
  final VoidCallback onSave;

  /// A player or a video above the name.
  final Widget? media;

  /// Only [media], while there is nothing else to say.
  final bool compact;

  /// Adds the sticker pack in the file.
  final VoidCallback? onInstall;

  /// Loads the picture to show, for files that may be one.
  final Future<Uint8List?> Function()? picture;

  @override
  Widget build(BuildContext context) {
    final strings = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final running =
        file.state == FileState.receiving ||
        file.state == FileState.waiting && progress != null;
    final status = switch (file.state) {
      FileState.waiting =>
        progress == null ? strings.attachmentAwaiting : strings.attachmentSending,
      FileState.offered => strings.attachmentIncoming,
      FileState.receiving => strings.attachmentReceiving,
      FileState.ready => null,
      FileState.ended => strings.attachmentEnded,
    };
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (media case final media?)
          Padding(
            padding: EdgeInsets.only(bottom: compact ? 0 : 8),
            child: media,
          ),
        if (picture case final load?)
          _Picture(key: ValueKey(file.meta), load: load),
        if (!compact)
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.insert_drive_file_outlined),
            const SizedBox(width: 8),
            Flexible(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    onInstall == null ? file.name : strings.stickerPack,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                  Text(
                    [?status, fileSizeText(file.size)].join(' · '),
                    style: theme.textTheme.bodySmall,
                  ),
                ],
              ),
            ),
          ],
        ),
        if (file.label.isNotEmpty) ...[
          const SizedBox(height: 6),
          Text(file.label, style: theme.textTheme.bodyLarge),
        ],
        if (running) ...[
          const SizedBox(height: 6),
          LinearProgressIndicator(value: progress, semanticsLabel: status),
        ],
        Wrap(
          children: [
            if (file.state == FileState.offered)
              TextButton(
                onPressed: online ? onAccept : null,
                child: Text(strings.attachmentAccept),
              ),
            if (onInstall != null &&
                (file.state == FileState.ready || outgoing))
              TextButton(
                key: const ValueKey('pack-install'),
                onPressed: onInstall,
                child: Text(strings.stickerPackAdd),
              ),
            if (file.state == FileState.ready && !compact)
              TextButton(
                onPressed: onSave,
                child: Text(strings.attachmentSave),
              ),
            if (file.state != FileState.ready && file.state != FileState.ended)
              TextButton(onPressed: onCancel, child: Text(strings.cancel)),
          ],
        ),
      ],
    );
  }

}

/// `1.5 MiB`.
String fileSizeText(int size) {
  if (size < 1024) return '$size B';
  final (value, unit) = size < 1 << 20
      ? (size / 1024, 'KiB')
      : size < 1 << 30
      ? (size / (1 << 20), 'MiB')
      : (size / (1 << 30), 'GiB');
  return '${value.toStringAsFixed(1)} $unit';
}

class _Picture extends StatefulWidget {
  const _Picture({super.key, required this.load});

  final Future<Uint8List?> Function() load;

  @override
  State<_Picture> createState() => _PictureState();
}

class _PictureState extends State<_Picture> {
  late final Future<Uint8List?> _bytes = widget.load();

  static Widget _image(Uint8List bytes, int width) => Image.memory(
    bytes,
    // Decoded at the shown size, whatever size the sender claims.
    cacheWidth: width,
    fit: BoxFit.contain,
    errorBuilder: (_, _, _) => const SizedBox.shrink(),
  );

  Future<void> _open(Uint8List bytes) => showDialog<void>(
    context: context,
    builder: (context) => Dialog.fullscreen(
      child: Stack(
        children: [
          Positioned.fill(
            child: InteractiveViewer(
              maxScale: 6,
              child: Center(child: _image(bytes, 2048)),
            ),
          ),
          SafeArea(
            child: IconButton(
              tooltip: MaterialLocalizations.of(context).closeButtonTooltip,
              onPressed: () => Navigator.pop(context),
              icon: const Icon(Icons.close_rounded),
            ),
          ),
        ],
      ),
    ),
  );

  @override
  Widget build(BuildContext context) => FutureBuilder(
    future: _bytes,
    builder: (context, snapshot) {
      final bytes = snapshot.data;
      if (bytes == null) return const SizedBox.shrink();
      return Padding(
        padding: const EdgeInsets.only(bottom: 8),
        child: GestureDetector(
          onTap: () => _open(bytes),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(12),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 280, maxWidth: 360),
              child: _image(
                bytes,
                (360 * MediaQuery.devicePixelRatioOf(context)).ceil(),
              ),
            ),
          ),
        ),
      );
    },
  );
}
