import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../l10n/app_localizations.dart';
import '../media/media_files.dart';
import '../messenger/shared_items.dart';
import '../stickers/sticker_packs.dart';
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
    if (isSticker(file.name, file.size) || isStickerPack(file.name)) continue;
    final voice = isVoice(file.name, file.size);
    if (kind == SharedKind.voice || voice) {
      if (kind == SharedKind.voice && voice) {
        yield (
          post: post,
          index: index,
          label: file.name,
          icon: Icons.mic_rounded,
        );
      }
      continue;
    }
    final icon = sharedIcon(file.name);
    final media = icon != Icons.description_outlined;
    if (media == (kind == SharedKind.media)) {
      yield (post: post, index: index, label: file.name, icon: icon);
    }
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
          onTap: () => Navigator.pop(context, post.id),
        );
      },
    );
  }
}
