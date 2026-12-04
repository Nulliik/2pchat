import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';

import '../chat/haptics.dart';
import '../l10n/app_localizations.dart';
import '../messenger/message_actions.dart';
import '../messenger/messenger_hub.dart';
import '../peer/peer_message_store.dart';
import 'builtin_stickers.dart';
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
  });

  final MessengerHub hub;
  final String peer;
  final PeerMessage message;
  final Widget file;

  @override
  State<StickerMessage> createState() => _StickerMessageState();
}

class _StickerMessageState extends State<StickerMessage> {
  late final Future<Uint8List?> _bytes = widget.hub.sticker(
    widget.peer,
    widget.message,
  );

  Future<void> _open(Uint8List bytes) async {
    final strings = AppLocalizations.of(context);
    final messenger = ScaffoldMessenger.of(context);
    final pack = stickerPackId(widget.message.file!.name);
    final action = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        content: SizedBox.square(
          dimension: 240,
          child: Image.memory(bytes, fit: BoxFit.contain),
        ),
        actions: [
          if (!widget.message.outgoing &&
              pack != null &&
              !builtinPackTitles.containsKey(pack))
            TextButton(
              key: const ValueKey('sticker-ask'),
              onPressed: () => Navigator.pop(context, 'ask'),
              child: Text(strings.stickerAskPack),
            ),
          TextButton(
            key: const ValueKey('sticker-keep'),
            onPressed: () => Navigator.pop(context, 'keep'),
            child: Text(strings.stickerAdd),
          ),
        ],
      ),
    );
    if (!mounted) return;
    try {
      if (action == 'ask') {
        await widget.hub.engine.askStickers(widget.peer, pack!);
        messenger.showSnackBar(SnackBar(content: Text(strings.stickerAsked)));
      } else if (action == 'keep') {
        final label = widget.message.file!.label;
        final key = await choosePack(context, widget.hub);
        if (key == null) return;
        await widget.hub.stickers.addReceived(
          key,
          widget.peer,
          widget.message,
          label.isEmpty ? '🙂' : label,
        );
        Haptics.done();
        messenger.showSnackBar(SnackBar(content: Text(strings.stickerAdded)));
      }
    } catch (_) {
      messenger.showSnackBar(SnackBar(content: Text(strings.stickerError)));
    }
  }

  @override
  Widget build(BuildContext context) => FutureBuilder(
    future: _bytes,
    builder: (context, snapshot) {
      if (snapshot.connectionState != ConnectionState.done) {
        return const SizedBox.square(dimension: 160);
      }
      final bytes = snapshot.data;
      if (bytes == null) return widget.file;
      return Semantics(
        label: messagePreview(AppLocalizations.of(context), widget.message),
        child: GestureDetector(
          onTap: () => _open(bytes),
          child: SizedBox.square(
            dimension: 160,
            child: Image.memory(
              bytes,
              fit: BoxFit.contain,
              gaplessPlayback: true,
              errorBuilder: (_, _, _) => widget.file,
            ),
          ),
        ),
      );
    },
  );
}
