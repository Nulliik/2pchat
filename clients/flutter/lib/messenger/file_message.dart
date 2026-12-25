import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';

import '../l10n/app_localizations.dart';
import '../media/picture_sizes.dart';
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
    this.preview,
    this.onInstall,
    this.onOpenOneTime,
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

  /// Opens a sealed photo or video after consuming it.
  final VoidCallback? onOpenOneTime;

  /// Loads the picture to show, for files that may be one.
  final Future<Uint8List?> Function()? picture;

  /// Loads the sender's preview, shown while the file is offered or arriving;
  /// the progress is then drawn on it.
  final Future<Uint8List?> Function()? preview;

  @override
  Widget build(BuildContext context) {
    final strings = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final running =
        file.state == FileState.receiving ||
        file.state == FileState.waiting && progress != null;
    final status = switch (file.state) {
      FileState.waiting =>
        progress == null
            ? strings.attachmentAwaiting
            : strings.attachmentSending,
      FileState.offered => strings.attachmentIncoming,
      FileState.receiving => strings.attachmentReceiving,
      FileState.ready => null,
      FileState.ended => strings.attachmentEnded,
      FileState.removed => strings.attachmentRemoved,
      FileState.viewed => strings.attachmentViewed,
    };
    if (file.oneTime && file.state == FileState.viewed) {
      return Text(strings.messageDeleted, style: theme.textTheme.bodySmall);
    }
    if (file.oneTime) {
      if ((file.state == FileState.ready ||
              outgoing && file.state == FileState.waiting) &&
          onOpenOneTime != null) {
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Semantics(
              button: true,
              label: strings.attachmentViewOnce,
              child: InkWell(
                onTap: onOpenOneTime,
                borderRadius: BorderRadius.circular(14),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(14),
                  child: SizedBox(
                    width: 240,
                    height: 150,
                    child: _OneTimePreview(
                      key: ValueKey(file.state),
                      load: preview,
                    ),
                  ),
                ),
              ),
            ),
            const SizedBox(height: 6),
            TextButton.icon(
              key: const ValueKey('one-time-open'),
              onPressed: onOpenOneTime,
              icon: const Icon(Icons.visibility_outlined),
              label: Text(strings.attachmentViewOnce),
            ),
          ],
        );
      }
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (media case final media?)
          Padding(
            padding: EdgeInsets.only(bottom: compact ? 0 : 8),
            child: media,
          ),
        if (!file.oneTime && onOpenOneTime == null && picture != null)
          _Picture(key: ValueKey(file.meta), id: file.meta, load: picture!),
        if (preview case final load?
            when !file.oneTime && (file.state == FileState.offered || running))
          _Preview(
            key: ValueKey('preview ${file.meta}'),
            load: load,
            progress: running ? progress : null,
            receiving: running,
            label: status,
            onAccept: online ? onAccept : null,
          ),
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
                      [
                        ?status,
                        fileProgressText(file.size, running ? progress : null),
                      ].join(' · '),
                      style: theme.textTheme.bodySmall,
                    ),
                  ],
                ),
              ),
            ],
          ),
        if (file.label.isNotEmpty && !file.oneTime) ...[
          const SizedBox(height: 6),
          Text(file.label, style: theme.textTheme.bodyLarge),
        ],
        if (file.oneTime && file.state != FileState.ready) ...[
          const SizedBox(height: 8),
          Text(status ?? strings.attachmentViewed),
        ],
        // A one-time file keeps its preview hidden until it is opened, so the
        // bar is the only sign of how much arrived.
        if (running && (preview == null || file.oneTime)) ...[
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
            if (file.state == FileState.ready && !compact && !file.oneTime)
              TextButton(
                onPressed: onSave,
                child: Text(strings.attachmentSave),
              ),
            if (file.state != FileState.ready &&
                file.state != FileState.ended &&
                file.state != FileState.removed &&
                file.state != FileState.viewed)
              TextButton(onPressed: onCancel, child: Text(strings.cancel)),
          ],
        ),
      ],
    );
  }
}

class _OneTimePreview extends StatefulWidget {
  const _OneTimePreview({super.key, required this.load});
  final Future<Uint8List?> Function()? load;

  @override
  State<_OneTimePreview> createState() => _OneTimePreviewState();
}

class _OneTimePreviewState extends State<_OneTimePreview> {
  late final Future<Uint8List?> _bytes = widget.load?.call() ?? Future.value();

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return FutureBuilder<Uint8List?>(
      future: _bytes,
      builder: (context, snapshot) => Stack(
        fit: StackFit.expand,
        children: [
          ColoredBox(color: colors.primaryContainer),
          if (snapshot.data case final bytes?)
            ImageFiltered(
              imageFilter: ui.ImageFilter.blur(sigmaX: 18, sigmaY: 18),
              child: Image.memory(
                bytes,
                fit: BoxFit.cover,
                excludeFromSemantics: true,
              ),
            ),
          Center(
            child: Icon(
              Icons.visibility_outlined,
              color: colors.onPrimaryContainer,
              size: 32,
            ),
          ),
        ],
      ),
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

/// `3.2 MiB / 10.0 MiB` while [progress] is known, else the [size] alone.
String fileProgressText(int size, double? progress) {
  if (progress == null) return fileSizeText(size);
  final done = (size * progress.clamp(0.0, 1.0)).round();
  return '${fileSizeText(done)} / ${fileSizeText(size)}';
}

/// The sender's preview with what happens to the file in the middle: a button
/// that accepts it, then the part that arrived. Without a preview only the
/// progress shows.
class _Preview extends StatefulWidget {
  const _Preview({
    super.key,
    required this.load,
    required this.progress,
    required this.receiving,
    required this.label,
    required this.onAccept,
  });

  final Future<Uint8List?> Function() load;
  final double? progress;
  final bool receiving;
  final String? label;
  final VoidCallback? onAccept;

  @override
  State<_Preview> createState() => _PreviewState();
}

class _PreviewState extends State<_Preview> {
  late final Future<Uint8List?> _bytes = widget.load();

  @override
  Widget build(BuildContext context) => FutureBuilder(
    future: _bytes,
    builder: (context, snapshot) {
      final bytes = snapshot.data;
      if (bytes == null) {
        if (!widget.receiving ||
            snapshot.connectionState != ConnectionState.done) {
          return const SizedBox.shrink();
        }
        return Padding(
          padding: const EdgeInsets.only(bottom: 6),
          child: LinearProgressIndicator(
            value: widget.progress,
            semanticsLabel: widget.label,
          ),
        );
      }
      return Padding(
        padding: const EdgeInsets.only(bottom: 8),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(12),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 280, maxWidth: 360),
            child: Stack(
              alignment: Alignment.center,
              children: [
                Image.memory(
                  bytes,
                  fit: BoxFit.contain,
                  gaplessPlayback: true,
                  errorBuilder: (_, _, _) =>
                      const SizedBox(width: 160, height: 120),
                ),
                DecoratedBox(
                  decoration: const BoxDecoration(
                    color: Colors.black54,
                    shape: BoxShape.circle,
                  ),
                  child: widget.receiving
                      ? Padding(
                          padding: const EdgeInsets.all(8),
                          child: SizedBox.square(
                            dimension: 44,
                            child: CircularProgressIndicator(
                              key: const ValueKey('preview-progress'),
                              value: widget.progress,
                              strokeWidth: 4,
                              color: Colors.white,
                              backgroundColor: Colors.white24,
                              semanticsLabel: widget.label,
                            ),
                          ),
                        )
                      : IconButton(
                          key: const ValueKey('preview-accept'),
                          iconSize: 36,
                          color: Colors.white,
                          tooltip: widget.label,
                          onPressed: widget.onAccept,
                          icon: const Icon(Icons.download_rounded),
                        ),
                ),
              ],
            ),
          ),
        ),
      );
    },
  );
}

class _Picture extends StatefulWidget {
  const _Picture({super.key, required this.id, required this.load});

  final String id;
  final Future<Uint8List?> Function() load;

  @override
  State<_Picture> createState() => _PictureState();
}

class _PictureState extends State<_Picture> {
  static const _box = Size(360, 280);

  late final Future<Uint8List?> _bytes = _load();

  late final _shown = ShownPictures.of(widget.id);

  Future<Uint8List?> _load() async {
    if (_shown case final bytes?) return bytes;
    final bytes = await widget.load();
    if (bytes != null) {
      await PictureSizes.learn(widget.id, bytes);
      ShownPictures.keep(widget.id, bytes);
    }
    return bytes;
  }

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
    initialData: _shown,
    builder: (context, snapshot) {
      // Known from before, the size is kept while it loads again.
      final shown = PictureSizes.shown(widget.id, _box);
      final bytes = snapshot.data;
      if (bytes == null) {
        return shown == null || snapshot.connectionState == ConnectionState.done
            ? const SizedBox.shrink()
            : Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: SizedBox.fromSize(size: shown),
              );
      }
      return Padding(
        padding: const EdgeInsets.only(bottom: 8),
        child: GestureDetector(
          onTap: () => _open(bytes),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(12),
            child: ConstrainedBox(
              constraints: shown == null
                  ? BoxConstraints(maxHeight: _box.height, maxWidth: _box.width)
                  : BoxConstraints.tight(shown),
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
