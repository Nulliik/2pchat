import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../chat/haptics.dart';
import '../l10n/app_localizations.dart';
import '../media/media_controller.dart';
import '../media/media_files.dart';
import '../media/video_page.dart';
import '../peer/peer_message_store.dart';
import 'chat_files.dart';
import 'messenger_hub.dart';
import 'shared_media_viewer.dart';

enum SharedKind { media, files, links, voice }

final _webLink = RegExp(r'''https?://[^\s<>"']+''', caseSensitive: false);
final _punctuation = RegExp(r'[.,;!?)\]}]+$');
final _photoName = RegExp(
  r'\.(jpg|jpeg|png|gif|webp|bmp|heic)$',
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

bool sharedKindIncludesFile(SharedKind kind, String name, int size) {
  final fileKind = chatFileKindByName(name, size);
  return switch (kind) {
    SharedKind.media => fileKind == ChatFileKind.media,
    SharedKind.files => fileKind == ChatFileKind.files,
    SharedKind.voice => fileKind == ChatFileKind.voice,
    SharedKind.links => false,
  };
}

/// One-time files stay listed only while they can still be opened; viewed or
/// gone ones must not leave an entry in the shared tabs.
bool sharedFileAvailable(PeerMessage message) {
  final file = message.file;
  if (file == null) return false;
  if (!file.oneTime) return true;
  return file.state == FileState.ready ||
      (message.outgoing && file.state == FileState.waiting);
}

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
        !sharedFileAvailable(message) ||
        !sharedKindIncludesFile(widget.kind, file.name, file.size)) {
      return;
    }
    final icon = sharedIcon(file.name);
    yield (
      message: message,
      label: file.name,
      icon: widget.kind == SharedKind.voice ? Icons.mic_rounded : icon,
    );
  }

  Future<void> _openMedia(int index) async {
    final selected = await Navigator.of(context).push<Object?>(
      MaterialPageRoute(
        builder: (_) => SharedMediaViewer(
          items: [for (final item in _items) _viewerItem(item)],
          initialIndex: index,
        ),
      ),
    );
    if (mounted && selected is PeerMessage) {
      Navigator.pop<PeerMessage>(context, selected);
    }
  }

  void _jumpToMessage(PeerMessage message) {
    Haptics.select();
    Navigator.pop<PeerMessage>(context, message);
  }

  SharedMediaEntry _viewerItem(_Item item) {
    final file = item.message.file!;
    final video = isVideoName(file.name);
    final date = MaterialLocalizations.of(context)
        .formatShortDate(item.message.time.toLocal());
    return (
      key: '${item.message.sequence}:${file.meta}',
      name: item.label,
      subtitle: date,
      source: item.message,
      video: video,
      load: () => video ? _videoPreview(item.message) : _picture(item.message),
      play: video ? () => _playVideo(item.message) : null,
    );
  }

  Future<Uint8List?> _picture(PeerMessage message) async {
    final file = message.file!;
    if (file.oneTime) {
      if (file.state != FileState.ready &&
          !(message.outgoing && file.state == FileState.waiting)) {
        return null;
      }
      return widget.hub.previews.oneTime(
        widget.peer,
        file.meta,
        outgoing: message.outgoing,
      );
    }
    return widget.hub.picture(widget.peer, message);
  }

  Future<Uint8List?> _videoPreview(PeerMessage message) async {
    final file = message.file!;
    if (file.oneTime) {
      if (file.state != FileState.ready &&
          !(message.outgoing && file.state == FileState.waiting)) {
        return null;
      }
      return widget.hub.previews.oneTime(
        widget.peer,
        file.meta,
        outgoing: message.outgoing,
      );
    }
    final poster = await widget.hub.posters.of(
      widget.peer,
      file.meta,
      outgoing: message.outgoing,
    );
    if (poster == null) return null;
    final bytes = await poster.image.toByteData(format: ui.ImageByteFormat.png);
    return bytes?.buffer.asUint8List();
  }

  Future<void> _playVideo(PeerMessage message) async {
    final file = message.file!;
    int? handle;
    var secureEnabled = false;
    final incomingOneTime = file.oneTime && !message.outgoing;
    try {
      if (file.oneTime) {
        await widget.hub.setOneTimeScreenSecure(true);
        secureEnabled = true;
      }
      handle = file.oneTime
          ? incomingOneTime
                ? await widget.hub.consumeOneTimeMedia(widget.peer, message)
                : await widget.hub.engine.openOneTimeMedia(
                    widget.peer,
                    file.meta,
                    outgoing: true,
                  )
          : await widget.hub.engine.openMedia(
              widget.peer,
              file.meta,
              outgoing: message.outgoing,
            );
      if (handle == null) return;
      if (!mounted) return;
      final opened = handle;
      await Navigator.push<void>(
        context,
        MaterialPageRoute(
          fullscreenDialog: true,
          builder: (_) => VideoPage(
            title: file.name,
            open: () => MediaController.open(handle: opened, video: true),
          ),
        ),
      );
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.maybeOf(context)?.showSnackBar(
          SnackBar(content: Text(AppLocalizations.of(context).mediaError)),
        );
      }
    } finally {
      if (handle != null) await widget.hub.engine.closeMedia(handle);
      if (incomingOneTime && handle != null) {
        await widget.hub.finishOneTimeMedia(widget.peer, message);
      }
      if (secureEnabled) {
        await widget.hub
            .setOneTimeScreenSecure(false)
            .catchError((Object _) {});
      }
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
          primary: true,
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
              onTap: () => _openMedia(index),
              onLongPress: () => _jumpToMessage(item.message),
            );
          },
        ),
      );
    }
    return ListView.builder(
      primary: true,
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
          onTap: widget.kind == SharedKind.media
              ? () => _openMedia(index)
              : () => _jumpToMessage(item.message),
          onLongPress: () => _jumpToMessage(item.message),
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
    return LayoutBuilder(
      builder: (context, constraints) => SingleChildScrollView(
        primary: true,
        key: const ValueKey('shared-empty'),
        padding: const EdgeInsets.all(24),
        child: ConstrainedBox(
          constraints: BoxConstraints(
            minHeight: (constraints.maxHeight - 48).clamp(0, double.infinity),
          ),
          child: Center(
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
    required this.onLongPress,
  });

  final MessengerHub hub;
  final String peer;
  final _Item item;
  final VoidCallback onTap;
  final VoidCallback onLongPress;

  @override
  State<_MediaTile> createState() => _MediaTileState();
}

class _MediaTileState extends State<_MediaTile> {
  late final Future<Uint8List?> _preview = _load();

  Future<Uint8List?> _load() {
    final file = widget.item.message.file;
    if (file == null ||
        !sharedFileAvailable(widget.item.message) ||
        (!file.oneTime && file.state != FileState.ready)) {
      return Future.value(null);
    }
    if (file.oneTime) {
      return widget.hub.previews.oneTime(
        widget.peer,
        file.meta,
        outgoing: widget.item.message.outgoing,
      );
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
      onLongPress: widget.onLongPress,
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
