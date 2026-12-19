import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../chat/haptics.dart';
import '../engine/engine_service.dart';
import '../l10n/app_localizations.dart';
import '../media/media_files.dart';
import '../media/media_controller.dart';
import '../media/video_page.dart';
import '../messenger/shared_items.dart';
import '../messenger/shared_media_viewer.dart';
import 'group_models.dart';
import 'groups.dart';

/// Media, files and links of a group. Returns the message that was chosen.
Future<String?> showGroupShared(
  BuildContext context,
  Groups groups,
  String group,
) => Navigator.of(context).push<String>(
  MaterialPageRoute(
    builder: (_) => _GroupSharedPage(groups: groups, group: group),
  ),
);

class _GroupSharedPage extends StatelessWidget {
  const _GroupSharedPage({required this.groups, required this.group});

  final Groups groups;
  final String group;

  @override
  Widget build(BuildContext context) {
    final strings = AppLocalizations.of(context);
    return DefaultTabController(
      length: SharedKind.values.length,
      child: Scaffold(
        appBar: AppBar(
          title: Text(strings.groupShared),
          bottom: TabBar(
            tabs: [
              Tab(text: strings.sharedMedia),
              Tab(text: strings.sharedFiles),
              Tab(text: strings.sharedLinks),
              Tab(text: strings.sharedVoice),
            ],
          ),
        ),
        body: SafeArea(
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 760),
              child: TabBarView(
                children: [
                  for (final kind in SharedKind.values)
                    GroupSharedList(groups: groups, group: group, kind: kind),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// [index] is that of the attachment, or -1 for a link.
typedef GroupSharedItem = ({
  GroupPost post,
  int index,
  String label,
  IconData icon,
});

Iterable<GroupSharedItem> groupSharedItems(
  GroupPost post,
  SharedKind kind,
) sync* {
  if (post.deleted) return;
  if (kind == SharedKind.links) {
    for (final link in webLinks(post.text)) {
      yield (post: post, index: -1, label: link, icon: Icons.link_rounded);
    }
    return;
  }
  for (final (index, file) in post.files.indexed) {
    if (!sharedKindIncludesFile(kind, file.name, file.size)) continue;
    final icon = sharedIcon(file.name);
    yield (
      post: post,
      index: index,
      label: file.name,
      icon: kind == SharedKind.voice ? Icons.mic_rounded : icon,
    );
  }
}

class GroupSharedList extends StatefulWidget {
  const GroupSharedList({
    super.key,
    required this.groups,
    required this.group,
    required this.kind,
    this.from,
  });

  final Groups groups;
  final String group;
  final SharedKind kind;

  /// Only what this member sent.
  final String? from;

  @override
  State<GroupSharedList> createState() => _GroupSharedListState();
}

class _GroupSharedListState extends State<GroupSharedList>
    with AutomaticKeepAliveClientMixin<GroupSharedList> {
  final _items = <GroupSharedItem>[];
  String _before = '';
  bool _more = true;
  bool _loading = false;
  bool _failed = false;

  Future<void> _openMedia(int index) async {
    final selected = await Navigator.of(context).push<Object?>(
      MaterialPageRoute(
        builder: (_) => SharedMediaViewer(
          items: [for (final item in _items) _viewerItem(item)],
          initialIndex: index,
        ),
      ),
    );
    if (mounted && selected is String) Navigator.pop(context, selected);
  }

  void _jumpToPost(String id) {
    Haptics.select();
    Navigator.pop(context, id);
  }

  SharedMediaEntry _viewerItem(GroupSharedItem item) {
    final file = item.post.files[item.index];
    final ref = GroupFileRef(widget.group, item.post.id, item.index);
    final video = isVideoName(file.name);
    final date = MaterialLocalizations.of(context)
        .formatShortDate(item.post.time.toLocal());
    return (
      key: '${item.post.id}:${item.index}',
      name: item.label,
      subtitle: date,
      source: item.post.id,
      video: video,
      load: video
          ? () => _videoPreview(ref.peer, ref.meta, item.post.mine)
          : () => widget.groups.file(widget.group, item.post.id, item.index),
      play: video
          ? () => _playVideo(item.post, file, ref.peer, ref.meta)
          : null,
    );
  }

  Future<Uint8List?> _videoPreview(
    String peer,
    String meta,
    bool outgoing,
  ) async {
    final poster = await widget.groups.hub.posters.of(
      peer,
      meta,
      outgoing: outgoing,
    );
    if (poster == null) return null;
    final bytes = await poster.image.toByteData(format: ui.ImageByteFormat.png);
    return bytes?.buffer.asUint8List();
  }

  Future<void> _playVideo(
    GroupPost post,
    GroupFile file,
    String peer,
    String meta,
  ) async {
    int? handle;
    try {
      handle = await widget.groups.hub.engine.openMedia(
        peer,
        meta,
        outgoing: post.mine,
      );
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
      if (handle != null) await widget.groups.hub.engine.closeMedia(handle);
    }
  }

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
    final added = <GroupSharedItem>[];
    var before = _before;
    var more = true;
    try {
      for (
        var scanned = 0;
        scanned < 8 && more && added.length < 20;
        scanned++
      ) {
        final page = await widget.groups.posts(
          widget.group,
          before: before,
          limit: 100,
        );
        if (!mounted) return;
        final posts = page.posts.where((post) => !post.waiting).toList();
        for (final post in posts.reversed) {
          if (widget.from != null && post.from != widget.from) continue;
          added.addAll(groupSharedItems(post, widget.kind));
        }
        more = page.more && posts.isNotEmpty;
        if (posts.isNotEmpty) before = posts.first.id;
      }
      setState(() {
        _items.addAll(added);
        _before = before;
        _more = more;
      });
    } catch (_) {
      if (mounted) setState(() => _failed = true);
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final strings = AppLocalizations.of(context);
    if (_items.isEmpty && !_more) {
      return Center(child: Text(strings.sharedEmpty));
    }
    return ListView.builder(
      padding: const EdgeInsets.symmetric(vertical: 8),
      itemCount: _items.length + (_more ? 1 : 0),
      itemBuilder: (context, at) {
        if (at == _items.length) {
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
        final (:post, :index, :label, :icon) = _items[at];
        final file = index < 0 ? null : post.files[index];
        final thumbnail =
            icon == Icons.image_outlined &&
            file != null &&
            file.complete &&
            file.size <= 8 * 1024 * 1024;
        final date = MaterialLocalizations.of(context)
            .formatShortDate(post.time.toLocal());
        return ListTile(
          key: ValueKey('shared-${post.id}-$index-$label'),
          leading: thumbnail
              ? SharedPhoto(
                  load: () => widget.groups.file(widget.group, post.id, index),
                )
              : Icon(icon),
          title: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis),
          subtitle: Text(
            '${widget.groups.nameOf(post.from, post.name)} · $date',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          trailing: file == null
              ? IconButton(
                  tooltip: MaterialLocalizations.of(context).copyButtonLabel,
                  onPressed: () =>
                      Clipboard.setData(ClipboardData(text: label)),
                  icon: const Icon(Icons.copy_rounded),
                )
              : null,
          onTap: widget.kind == SharedKind.media
              ? () => _openMedia(at)
              : () => _jumpToPost(post.id),
          onLongPress: () => _jumpToPost(post.id),
        );
      },
    );
  }
}
