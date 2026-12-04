import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../l10n/app_localizations.dart';
import '../media/media_files.dart';
import '../peer/peer_message_store.dart';
import '../stickers/sticker_packs.dart';
import 'messenger_hub.dart';

enum SharedKind { media, files, links, voice }

final _webLink = RegExp(r'''https?://[^\s<>"']+''', caseSensitive: false);
final _punctuation = RegExp(r'[.,;!?)\]}]+$');
final _photoName = RegExp(
  r'\.(jpg|jpeg|png|gif|webp|bmp)$',
  caseSensitive: false,
);

Iterable<String> webLinks(String text) sync* {
  final links = _webLink
      .allMatches(text)
      .map((match) => match[0]!.replaceFirst(_punctuation, ''))
      .toSet();
  for (final link in links) {
    final uri = Uri.tryParse(link);
    if (uri != null && uri.host.isNotEmpty && uri.userInfo.isEmpty) yield link;
  }
}

IconData sharedIcon(String name) => switch (name) {
  _ when _photoName.hasMatch(name) => Icons.image_outlined,
  _ when isVideoName(name) => Icons.movie_outlined,
  _ when isAudioName(name) => Icons.headphones_rounded,
  _ => Icons.description_outlined,
};

typedef _Item = ({PeerMessage message, String label, IconData icon});

class SharedItems extends StatefulWidget {
  const SharedItems({
    super.key,
    required this.hub,
    required this.peer,
    required this.kind,
  });

  final MessengerHub hub;
  final String peer;
  final SharedKind kind;

  @override
  State<SharedItems> createState() => _SharedItemsState();
}

class _SharedItemsState extends State<SharedItems>
    with AutomaticKeepAliveClientMixin<SharedItems> {
  final _items = <_Item>[];
  int? _cursor;
  bool _more = true;
  bool _loading = false;
  bool _failed = false;

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    if (_loading || !_more) return;
    setState(() {
      _loading = true;
      _failed = false;
    });
    final added = <_Item>[];
    var before = _cursor;
    var more = true;
    try {
      for (
        var scanned = 0;
        scanned < 8 && more && added.length < 20;
        scanned++
      ) {
        final page = await widget.hub.page(widget.peer, before: before);
        if (!mounted) return;
        if (page.messages.isEmpty) {
          more = false;
          break;
        }
        added.addAll(page.messages.expand(_itemsFrom));
        before = page.messages.last.sequence;
        more = page.hasMore;
      }
      setState(() {
        _items.addAll(added);
        _cursor = before;
        _more = more;
      });
    } catch (_) {
      if (mounted) setState(() => _failed = true);
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Iterable<_Item> _itemsFrom(PeerMessage message) sync* {
    if (message.notice) return;
    if (widget.kind == SharedKind.links) {
      for (final link in webLinks(message.text)) {
        yield (message: message, label: link, icon: Icons.link_rounded);
      }
      return;
    }
    final file = message.file;
    if (file == null ||
        isSticker(file.name, file.size) ||
        isStickerPack(file.name)) {
      return;
    }
    final icon = sharedIcon(file.name);
    final media = icon != Icons.description_outlined;
    if (widget.kind == SharedKind.voice) {
      if (isVoice(file.name, file.size)) {
        yield (message: message, label: file.name, icon: Icons.mic_rounded);
      }
    } else if (media == (widget.kind == SharedKind.media)) {
      yield (message: message, label: file.name, icon: icon);
    }
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final strings = AppLocalizations.of(context);
    if (_items.isEmpty && !_more) {
      final (icon, title, description) = switch (widget.kind) {
        SharedKind.media => (
          Icons.image_outlined,
          strings.sharedMediaEmptyTitle,
          strings.sharedMediaEmptyHint,
        ),
        SharedKind.files => (
          Icons.folder_outlined,
          strings.sharedFilesEmptyTitle,
          strings.sharedFilesEmptyHint,
        ),
        SharedKind.links => (
          Icons.link_rounded,
          strings.sharedLinksEmptyTitle,
          strings.sharedLinksEmptyHint,
        ),
        SharedKind.voice => (
          Icons.mic_none_rounded,
          strings.sharedVoiceEmptyTitle,
          strings.sharedVoiceEmptyHint,
        ),
      };
      final theme = Theme.of(context);
      final colors = theme.colorScheme;
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(28),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 104,
                height: 104,
                decoration: BoxDecoration(
                  color: colors.primaryContainer,
                  shape: BoxShape.circle,
                  border: Border.all(color: colors.outlineVariant, width: 2),
                ),
                child: Icon(icon, size: 48, color: colors.primary),
              ),
              const SizedBox(height: 24),
              Text(
                title,
                textAlign: TextAlign.center,
                style: theme.textTheme.headlineSmall?.copyWith(
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 12),
              Text(
                description,
                textAlign: TextAlign.center,
                style: theme.textTheme.bodyLarge?.copyWith(
                  color: colors.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
      );
    }
    return ListView.builder(
      padding: const EdgeInsets.symmetric(vertical: 8),
      itemCount: _items.length + (_more ? 1 : 0),
      itemBuilder: (context, index) {
        if (index == _items.length) {
          return Center(
            child: _loading
                ? const Padding(
                    padding: EdgeInsets.all(16),
                    child: CircularProgressIndicator(),
                  )
                : TextButton(
                    onPressed: _load,
                    child: Text(_failed ? strings.retry : strings.loadOlder),
                  ),
          );
        }
        final item = _items[index];
        final file = item.message.file;
        final thumbnail =
            item.icon == Icons.image_outlined &&
            file != null &&
            file.state == FileState.ready &&
            MessengerHub.isPicture(file);
        final date = MaterialLocalizations.of(context)
            .formatShortDate(item.message.time.toLocal());
        return ListTile(
          leading: thumbnail
              ? SharedPhoto(
                  key: ValueKey(item.message.sequence),
                  load: () => widget.hub.picture(widget.peer, item.message),
                )
              : Icon(item.icon),
          title: Text(item.label, maxLines: 1, overflow: TextOverflow.ellipsis),
          subtitle: Text(date),
          trailing: widget.kind == SharedKind.links
              ? IconButton(
                  tooltip: MaterialLocalizations.of(context).copyButtonLabel,
                  onPressed: () =>
                      Clipboard.setData(ClipboardData(text: item.label)),
                  icon: const Icon(Icons.copy_rounded),
                )
              : null,
          onTap: () => Navigator.pop(context, item.message),
        );
      },
    );
  }
}

class SharedPhoto extends StatefulWidget {
  const SharedPhoto({super.key, required this.load});

  final Future<Uint8List?> Function() load;

  @override
  State<SharedPhoto> createState() => _SharedPhotoState();
}

class _SharedPhotoState extends State<SharedPhoto> {
  late final _bytes = widget.load();

  @override
  Widget build(BuildContext context) => FutureBuilder(
    future: _bytes,
    builder: (context, snapshot) {
      final bytes = snapshot.data;
      return SizedBox.square(
        dimension: 48,
        child: bytes == null
            ? const Icon(Icons.image_outlined)
            : ClipRRect(
                borderRadius: BorderRadius.circular(8),
                child: Image.memory(
                  bytes,
                  cacheWidth: 144,
                  fit: BoxFit.cover,
                  errorBuilder: (_, _, _) => const Icon(Icons.image_outlined),
                ),
              ),
      );
    },
  );
}
