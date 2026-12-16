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

  // The grid scrolls through the enclosing NestedScrollView's inner
  // controller, so paging listens to notifications instead of owning a
  // ScrollController (which would detach it from the header).
  bool _onScroll(ScrollNotification notification) {
    if (notification.depth == 0 &&
        notification.metrics.axis == Axis.vertical &&
        notification.metrics.extentAfter <= 500) {
      unawaited(_load());
    }
    return false;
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
    if (widget.kind == SharedKind.voice) {
      if (isVoice(file.name, file.size)) {
        yield (message: message, label: file.name, icon: Icons.mic_rounded);
      }
      return;
    }
    if (widget.kind == SharedKind.media) {
      if (icon == Icons.image_outlined || isVideoName(file.name)) {
        yield (message: message, label: file.name, icon: icon);
      }
      return;
    }
    if (widget.kind == SharedKind.files &&
        icon == Icons.description_outlined &&
        !isAudioName(file.name)) {
      yield (message: message, label: file.name, icon: icon);
    }
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final strings = AppLocalizations.of(context);
    if (_items.isEmpty && !_more) return SharedEmptyNote(kind: widget.kind);
    if (widget.kind == SharedKind.media) {
      return NotificationListener<ScrollNotification>(
        onNotification: _onScroll,
        child: GridView.builder(
          padding: const EdgeInsets.all(2),
          gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: 4,
            crossAxisSpacing: 2,
            mainAxisSpacing: 2,
          ),
          itemCount: _items.length + (_more ? 1 : 0),
          itemBuilder: (context, index) {
            if (index == _items.length) {
              return Center(
                child: _loading
                    ? const CircularProgressIndicator()
                    : IconButton(
                        tooltip: _failed ? strings.retry : strings.loadOlder,
                        onPressed: _load,
                        icon: const Icon(Icons.more_horiz_rounded),
                      ),
              );
            }
            final item = _items[index];
            return _MediaTile(
              key: ValueKey(item.message.sequence),
              hub: widget.hub,
              peer: widget.peer,
              item: item,
              onTap: () => Navigator.pop(context, item.message),
            );
          },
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

/// What an empty tab of shared items says.
class SharedEmptyNote extends StatelessWidget {
  const SharedEmptyNote({super.key, required this.kind});

  final SharedKind kind;

  @override
  Widget build(BuildContext context) {
    final strings = AppLocalizations.of(context);
    final (icon, title, description) = switch (kind) {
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
      child: SingleChildScrollView(
        key: const ValueKey('shared-empty'),
        padding: const EdgeInsets.all(24),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 360),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 56,
                height: 56,
                decoration: BoxDecoration(
                  color: colors.surfaceContainerHighest,
                  shape: BoxShape.circle,
                ),
                child: Icon(icon, size: 28, color: colors.onSurfaceVariant),
              ),
              const SizedBox(height: 12),
              Text(
                title,
                textAlign: TextAlign.center,
                style: theme.textTheme.titleSmall,
              ),
              const SizedBox(height: 4),
              Text(
                description,
                textAlign: TextAlign.center,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: colors.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _MediaTile extends StatefulWidget {
  const _MediaTile({
    super.key,
    required this.hub,
    required this.peer,
    required this.item,
    required this.onTap,
  });

  final MessengerHub hub;
  final String peer;
  final _Item item;
  final VoidCallback onTap;

  @override
  State<_MediaTile> createState() => _MediaTileState();
}

class _MediaTileState extends State<_MediaTile> {
  late final Future<Uint8List?> _preview = _load();

  Future<Uint8List?> _load() {
    final file = widget.item.message.file;
    if (file == null || file.state != FileState.ready) {
      return Future.value(null);
    }
    return widget.hub.previews.of(
      widget.peer,
      file.meta,
      outgoing: widget.item.message.outgoing,
    );
  }

  @override
  Widget build(BuildContext context) => Material(
    color: Theme.of(context).colorScheme.surfaceContainerLow,
    child: InkWell(
      onTap: widget.onTap,
      child: Stack(
        fit: StackFit.expand,
        children: [
          FutureBuilder<Uint8List?>(
            future: _preview,
            builder: (context, snapshot) {
              final bytes = snapshot.data;
              if (bytes == null) {
                return Icon(
                  widget.item.icon,
                  size: 36,
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                );
              }
              return Image.memory(
                bytes,
                fit: BoxFit.cover,
                cacheWidth: 240,
                errorBuilder: (_, _, _) => Icon(widget.item.icon),
              );
            },
          ),
          if (isVideoName(widget.item.label))
            const Align(
              alignment: Alignment.bottomRight,
              child: Padding(
                padding: EdgeInsets.all(5),
                child: Icon(
                  Icons.play_arrow_rounded,
                  color: Colors.white,
                  shadows: [Shadow(blurRadius: 4, color: Colors.black87)],
                ),
              ),
            ),
        ],
      ),
    ),
  );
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
