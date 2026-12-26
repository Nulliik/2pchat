import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';

import '../chat/haptics.dart';
import '../l10n/app_localizations.dart';
import '../media/media_image.dart';
import '../messenger/message_actions.dart';
import '../messenger/messenger_hub.dart';
import '../peer/peer_message_store.dart';
import 'builtin_stickers.dart';
import 'sticker_motion.dart';
import 'sticker_pack_preview.dart';
import 'sticker_packs.dart';
import 'sticker_sheet.dart';

/// A sticker in a conversation, or [file] if it is not one after all.
class StickerMessage extends StatefulWidget {
  const StickerMessage({
    super.key,
    required this.hub,
    required this.peer,
    required this.message,
    required this.file,
    this.playEntrance = false,
    this.onEntrancePlayed,
  });

  final MessengerHub hub;
  final String peer;
  final PeerMessage message;
  final Widget file;
  final bool playEntrance;
  final VoidCallback? onEntrancePlayed;

  @override
  State<StickerMessage> createState() => _StickerMessageState();
}

class _StickerMessageState extends State<StickerMessage> {
  bool _imageReady = false;
  bool _imageReadyScheduled = false;
  bool _imageFailed = false;
  late bool _animate = widget.playEntrance;

  @override
  void didUpdateWidget(covariant StickerMessage oldWidget) {
    super.didUpdateWidget(oldWidget);
    _animate = widget.playEntrance;
  }

  late final Future<Uint8List?> _bytes = widget.hub.sticker(
    widget.peer,
    widget.message,
  );

  Future<void> _open(Uint8List bytes) async {
    final message = widget.message;
    final file = message.file!;
    final packId = stickerPackId(file.name);
    final installed = packId == null
        ? null
        : widget.hub.stickers.packById(packId);
    await showStickerActions(
      context: context,
      hub: widget.hub,
      bytes: bytes,
      name: file.name,
      emoji: file.label,
      onViewPack: installed == null
          ? null
          : () async {
              await showStickerPackPreview(
                context: context,
                load: () => Future.value(installed),
                picture: widget.hub.stickers.picture,
              );
            },
      onAsk: installed == null && !message.outgoing
          ? (pack) => widget.hub.requestStickerPack(widget.peer, pack)
          : null,
      onKeep: (key, emoji) =>
          widget.hub.stickers.addReceived(key, widget.peer, message, emoji),
    );
  }

  void _onImageFrame() {
    if (_imageReady || _imageReadyScheduled) return;
    _imageReadyScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      setState(() => _imageReady = true);
    });
  }

  void _onImageError() {
    if (_imageFailed) return;
    _imageFailed = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      widget.onEntrancePlayed?.call();
      setState(() {});
    });
  }

  @override
  Widget build(BuildContext context) => FutureBuilder(
    future: _bytes,
    builder: (context, snapshot) {
      if (snapshot.connectionState != ConnectionState.done) {
        return const SizedBox.square(dimension: 160);
      }
      final bytes = snapshot.data;
      if (bytes == null) {
        if (widget.playEntrance) _onImageError();
        return widget.file;
      }
      final image = MediaImage(
        bytes,
        fit: BoxFit.contain,
        gaplessPlayback: true,
        frameBuilder: (context, child, frame, wasSynchronouslyLoaded) {
          if (frame != null || wasSynchronouslyLoaded) _onImageFrame();
          return child;
        },
        errorBuilder: (_, _, _) {
          if (widget.playEntrance) _onImageError();
          return widget.file;
        },
      );
      final sticker = _animate && !_imageFailed
          ? VisibleMedia(
              child: StickerMotion(
                playOnce: widget.playEntrance,
                ready: _imageReady,
                onPlayed: widget.onEntrancePlayed,
                child: image,
              ),
            )
          : image;
      return Semantics(
        label: messagePreview(AppLocalizations.of(context), widget.message),
        child: GestureDetector(
          onTap: () => _open(bytes),
          child: SizedBox.square(dimension: 160, child: sticker),
        ),
      );
    },
  );
}

Future<void> showStickerActions({
  required BuildContext context,
  required MessengerHub hub,
  required Uint8List bytes,
  required String name,
  required String emoji,
  Future<void> Function(String pack)? onAsk,
  Future<void> Function()? onViewPack,
  required Future<void> Function(String key, String emoji) onKeep,
}) async {
  final strings = AppLocalizations.of(context);
  final messenger = ScaffoldMessenger.of(context);
  final pack = stickerPackId(name);
  final action = await showDialog<String>(
    context: context,
    builder: (context) => AlertDialog(
      content: SizedBox.square(
        dimension: 240,
        child: MediaImage(bytes, fit: BoxFit.contain),
      ),
      actions: [
        if ((onAsk != null || onViewPack != null) &&
            pack != null &&
            !builtinPackTitles.containsKey(pack))
          TextButton(
            key: const ValueKey('sticker-ask'),
            onPressed: () => Navigator.pop(context, 'ask'),
            child: Text(strings.stickerViewPack),
          ),
        TextButton(
          key: const ValueKey('sticker-keep'),
          onPressed: () => Navigator.pop(context, 'keep'),
          child: Text(strings.stickerAdd),
        ),
      ],
    ),
  );
  if (!context.mounted) return;
  try {
    if (action == 'ask' && pack != null && onViewPack != null) {
      await onViewPack();
      return;
    } else if (action == 'ask' && pack != null && onAsk != null) {
      await onAsk(pack);
      messenger.showSnackBar(SnackBar(content: Text(strings.stickerAsked)));
    } else if (action == 'keep') {
      final key = await choosePack(context, hub);
      if (key == null || !context.mounted) return;
      await onKeep(key, emoji.isEmpty ? '🙂' : emoji);
      Haptics.done();
      messenger.showSnackBar(SnackBar(content: Text(strings.stickerAdded)));
    }
  } catch (_) {
    messenger.showSnackBar(SnackBar(content: Text(strings.stickerError)));
  }
}
