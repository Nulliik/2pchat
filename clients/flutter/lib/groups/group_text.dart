import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';

import '../l10n/app_localizations.dart';
import '../keyboard_privacy.dart';
import '../media/media_files.dart';
import '../stickers/sticker_packs.dart';
import 'group_models.dart';
import 'groups.dart';

String base64Of(Uint8List bytes) => base64Encode(bytes);

/// What a message is called where it is not shown itself.
String groupPreview(
  AppLocalizations strings, {
  required String kind,
  required String text,
  required List<GroupFile> files,
}) {
  if (kind == 'poll') return '📊 $text';
  if (kind == 'media') {
    final first = files.firstOrNull;
    if (first != null && files.length == 1) {
      if (isSticker(first.name, first.size)) return strings.sticker;
      if (isVoice(first.name, first.size)) return '🎤 ${strings.voice}';
    }
    if (text.isNotEmpty) return text;
    if (files.length > 1) return strings.album;
    return first == null ? '📎' : '📎 ${first.name}';
  }
  return text;
}

/// The last message in the list of conversations.
String groupLastText(AppLocalizations strings, Groups groups, GroupPost post) {
  final text = post.deleted
      ? strings.groupDeleted
      : groupPreview(
          strings,
          kind: post.kind,
          text: post.text,
          files: post.files,
        );
  return post.mine ? text : '${groups.nameOf(post.from, post.name)}: $text';
}

String groupRoleText(AppLocalizations strings, GroupRole role) =>
    switch (role) {
      GroupRole.owner => strings.groupRoleOwner,
      GroupRole.administrator => strings.groupRoleAdministrator,
      GroupRole.moderator => strings.groupRoleModerator,
      GroupRole.member => strings.groupRoleMember,
    };

String groupChangeText(
  AppLocalizations strings,
  Groups groups,
  GroupChange change,
) {
  final name = groups.nameOf(change.peer, change.name);
  return switch (change.kind) {
    'member_added' =>
      change.status == 'ACTIVE'
          ? strings.groupLogJoined(name)
          : strings.groupLogInvited(change.by, name),
    'member_removed' =>
      change.status == 'BANNED'
          ? strings.groupLogBanned(change.by, name)
          : strings.groupLogRemoved(change.by, name),
    'role_changed' => strings.groupLogRole(
      change.by,
      name,
      groupRoleText(strings, change.role),
    ),
    'member_restricted' => strings.groupLogRestricted(change.by, name),
    'ownership_transferred' =>
      change.status == 'CLAIMED'
          ? strings.groupLogClaimed(name)
          : strings.groupLogTransferred(change.by, name),
    _ => strings.groupLogUpdated(change.by, change.title),
  };
}

/// Finds a message; returns its event.
Future<String?> showGroupSearch(
  BuildContext context,
  Groups groups,
  String group,
) => Navigator.of(context).push<String>(
  MaterialPageRoute(
    builder: (_) => _GroupSearch(groups: groups, group: group),
  ),
);

class _GroupSearch extends StatefulWidget {
  const _GroupSearch({required this.groups, required this.group});

  final Groups groups;
  final String group;

  @override
  State<_GroupSearch> createState() => _GroupSearchState();
}

class _GroupSearchState extends State<_GroupSearch> {
  Timer? _pause;
  int _run = 0;
  List<GroupPost>? _found;

  @override
  void dispose() {
    _run++;
    _pause?.cancel();
    super.dispose();
  }

  void _changed(String text) {
    final run = ++_run;
    _pause?.cancel();
    _pause = Timer(const Duration(milliseconds: 300), () async {
      List<GroupPost>? found;
      try {
        found = text.trim().isEmpty
            ? null
            : await widget.groups.search(widget.group, text);
      } catch (_) {
        found = const [];
      }
      if (mounted && run == _run) setState(() => _found = found);
    });
  }

  @override
  Widget build(BuildContext context) {
    final strings = AppLocalizations.of(context);
    final found = _found;
    return Scaffold(
      appBar: AppBar(
        title: TextField(
          enableIMEPersonalizedLearning: !KeyboardPrivacyScope.of(context)
              .enabled,
          key: const ValueKey('group-search-text'),
          autofocus: true,
          decoration: InputDecoration(hintText: strings.messageSearch),
          onChanged: _changed,
        ),
      ),
      body: found == null
          ? const SizedBox.shrink()
          : found.isEmpty
          ? Center(child: Text(strings.messageSearchEmpty))
          : ListView(
              children: [
                for (final post in found)
                  ListTile(
                    title: Text(widget.groups.nameOf(post.from, post.name)),
                    subtitle: Text(
                      groupPreview(
                        strings,
                        kind: post.kind,
                        text: post.text,
                        files: post.files,
                      ),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                    trailing: Text(
                      MaterialLocalizations.of(context)
                          .formatShortDate(post.time.toLocal()),
                    ),
                    onTap: () => Navigator.pop(context, post.id),
                  ),
              ],
            ),
    );
  }
}
