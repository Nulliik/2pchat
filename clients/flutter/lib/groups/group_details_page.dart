import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';

import '../engine/engine_service.dart';
import '../l10n/app_localizations.dart';
import '../keyboard_privacy.dart';
import '../messenger/file_transfer_files.dart';
import '../messenger/messenger_hub.dart';
import '../messenger/profile_dialog.dart';
import '../peer/peer_notifications.dart';
import '../profile/user_profile.dart';
import '../wallpaper/chat_wallpapers.dart';
import '../wallpaper/wallpaper_page.dart';
import 'group_dialogs.dart';
import 'group_models.dart';
import 'group_page.dart';
import 'group_person.dart';
import 'group_shared.dart';
import 'group_text.dart';
import 'groups.dart';

/// Members, settings and changes of a group. Returns a [GroupDetailsResult].
class GroupDetailsPage extends StatefulWidget {
  const GroupDetailsPage({
    super.key,
    required this.hub,
    required this.group,
    this.notifications,
  });

  final MessengerHub hub;
  final String group;
  final PeerNotifications? notifications;

  @override
  State<GroupDetailsPage> createState() => _GroupDetailsPageState();
}

class _GroupDetailsPageState extends State<GroupDetailsPage> {
  Groups get _groups => widget.hub.groups;
  StreamSubscription<String>? _changes;
  GroupDetails? _details;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _changes = _groups.changed
        .where((group) => group == widget.group || group.isEmpty)
        .listen((_) => unawaited(_load()));
    unawaited(_load());
  }

  @override
  void dispose() {
    unawaited(_changes?.cancel());
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final details = await _groups.details(widget.group);
      if (mounted) setState(() => _details = details);
    } catch (_) {
      // What is shown stays.
    }
  }

  /// Runs an action. Someone who is not the owner only asks for it.
  Future<bool> _run(
    String action,
    Map<String, Object?> args, {
    bool asks = false,
  }) async {
    setState(() => _busy = true);
    final done = await runGroupAction(
      context,
      _groups,
      widget.group,
      action,
      args,
      asks: asks && !(_details?.isOwner ?? true),
    );
    if (mounted) setState(() => _busy = false);
    return done;
  }

  Future<void> _invite() async {
    final details = _details!;
    final people = await chooseGroupContacts(
      context,
      widget.hub,
      without: {for (final person in details.people) person.fingerprint},
    );
    if (people == null || !mounted) return;
    await _run('invite', {
      'people': [
        for (final person in people)
          {'fingerprint': person.fingerprint, 'name': person.name},
      ],
    }, asks: true);
  }

  Future<void> _edit() async {
    final details = _details!;
    final result = await showDialog<({String title, String about})>(
      context: context,
      builder: (_) =>
          _InfoDialog(title: details.row.title, about: details.about),
    );
    if (result == null || !mounted) return;
    await _run('update', {
      'title': result.title,
      'about': result.about,
    }, asks: true);
  }

  Future<void> _picture() async {
    final strings = AppLocalizations.of(context);
    final messenger = ScaffoldMessenger.of(context);
    try {
      final file = await chooseFile();
      if (file == null) return;
      try {
        final avatar = await shrinkAvatar(await File(file.path).readAsBytes());
        if (avatar == null) throw const FormatException('image');
        if (mounted) {
          await _run('update', {'avatar': base64Of(avatar)}, asks: true);
        }
      } finally {
        await file.discard();
      }
    } catch (_) {
      messenger.showSnackBar(SnackBar(content: Text(strings.profileError)));
    }
  }

  Future<void> _wallpaper() async {
    final details = _details!;
    await Navigator.push<void>(
      context,
      MaterialPageRoute(
        builder: (_) => WallpaperPage(
          wallpapers: widget.hub.wallpapers,
          peer: '',
          initial: ChatWallpaper(
            meta: details.wallpaper,
            dim: details.dim,
            blur: details.blur,
          ),
          picture: _groups.picture(
            widget.group,
            details.wallpaper,
            wallpaper: true,
          ),
          apply: ({png, required dim, required blur}) async {
            String? data;
            if (png != null) {
              data = png.isEmpty
                  ? ''
                  : base64Of(
                      await widget.hub.engine.encodePicture(
                        png,
                        PictureFormat.wallpaper,
                      ),
                    );
            }
            if (data == null) {
              final now = await _groups.picture(
                widget.group,
                details.wallpaper,
                wallpaper: true,
              );
              data = now == null ? '' : base64Of(now);
            }
            await _groups.run(widget.group, 'update', {
              'wallpaper': data,
              'dim': dim,
              'blur': blur,
            });
          },
        ),
      ),
    );
  }

  Future<void> _leave() async {
    final strings = AppLocalizations.of(context);
    final details = _details!;
    final open = details.row.open;
    if (details.isOwner && open && details.people.length > 1) {
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text(strings.groupLeaveOwner)));
      return;
    }
    final frozen = details.row.state == GroupState.frozen;
    final sure = await askGroup(
      context,
      title: open ? strings.groupLeave : strings.groupGone,
      text: [
        open && !frozen ? strings.groupLeaveHint : strings.groupGoneHint,
        if (details.tor) strings.groupLeaveTor,
      ].join('\n\n'),
    );
    if (!sure || !mounted) return;
    if (await _run(open && !frozen ? 'leave' : 'gone', const {})) {
      await _groups.refresh().catchError((Object _) {});
      _close(const GroupIsGone());
    }
  }

  Future<void> _end() async {
    final strings = AppLocalizations.of(context);
    final sure = await askGroup(
      context,
      title: strings.groupEnd,
      text: strings.groupEndHint,
    );
    if (!sure || !mounted) return;
    if (await _run('resign', const {})) {
      await _groups.refresh().catchError((Object _) {});
      _close(const GroupIsGone());
    }
  }

  void _close(GroupDetailsResult result) {
    if (mounted) Navigator.pop<GroupDetailsResult>(context, result);
  }

  Future<void> _shared() async {
    final event = await showGroupShared(context, _groups, widget.group);
    if (event != null) _close(OpenPost(event));
  }

  /// Where the owner is lost, or the group frozen, people go on in another one.
  Future<void> _again() async {
    final details = _details!;
    final group = await showNewGroup(
      context,
      widget.hub,
      title: details.row.title,
      about: details.about,
      people: {
        for (final person in details.people)
          if (!person.me) person.fingerprint,
      },
    );
    if (group != null) _close(OpenGroup(group));
  }

  Future<void> _forget() async {
    final strings = AppLocalizations.of(context);
    final sure = await askGroup(
      context,
      title: strings.contactClear,
      text: strings.contactClearHint,
    );
    if (sure && mounted) await _run('forget', const {});
  }

  Future<void> _torOnly() async {
    final strings = AppLocalizations.of(context);
    final sure = await askGroup(
      context,
      title: strings.groupTorOnly,
      text: strings.groupTorOnlyHint,
    );
    if (sure && mounted) await _run('update', {'torOnly': true}, asks: true);
  }

  Future<void> _connections() async {
    final details = _details!;
    var tor = details.tor;
    final strings = AppLocalizations.of(context);
    final chosen = await showDialog<bool>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setState) => AlertDialog(
          scrollable: true,
          content: GroupConnections(
            tor: tor,
            allowed: _groups.torAllowed,
            onChanged: (value) => setState(() => tor = value),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: Text(strings.cancel),
            ),
            FilledButton(
              key: const ValueKey('group-connections-save'),
              onPressed: () =>
                  Navigator.pop(context, tor && _groups.torAllowed),
              child: Text(strings.profileSave),
            ),
          ],
        ),
      ),
    );
    if (chosen == null || chosen == details.tor || !mounted) return;
    if (await _run('tor', {'on': chosen}) && !chosen && mounted) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(strings.groupLeaveTor)));
    }
  }

  Future<void> _person(GroupPerson person) async {
    final result = await showGroupPerson(
      context,
      hub: widget.hub,
      group: widget.group,
      fingerprint: person.fingerprint,
      name: person.name,
    );
    if (result != null) _close(result);
  }

  Future<void> _log() => Navigator.push<void>(
    context,
    MaterialPageRoute(
      builder: (_) => _LogPage(groups: _groups, group: widget.group),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final strings = AppLocalizations.of(context);
    final details = _details;
    if (details == null) {
      return Scaffold(
        appBar: AppBar(title: Text(strings.groupInfo)),
        body: const Center(child: CircularProgressIndicator()),
      );
    }
    final active = details.row.state == GroupState.active;
    final running = details.row.open;
    return Scaffold(
      appBar: AppBar(
        title: Text(strings.groupInfo),
        actions: [
          if (active && details.canInfo)
            IconButton(
              key: const ValueKey('group-edit'),
              tooltip: strings.messageEdit,
              onPressed: _busy ? null : _edit,
              icon: const Icon(Icons.edit_rounded),
            ),
        ],
      ),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 760),
            child: ListView(
              children: [
                ListTile(
                  contentPadding: const EdgeInsets.all(16),
                  leading: GroupAvatar(
                    groups: _groups,
                    row: details.row,
                    radius: 28,
                  ),
                  title: Text(details.row.title),
                  subtitle: details.about.isEmpty
                      ? null
                      : SelectableText(details.about),
                ),
                if (details.waiting > 0)
                  ListTile(
                    leading: const Icon(Icons.hourglass_empty_rounded),
                    title: Text(strings.groupWaiting(details.waiting)),
                  ),
                SwitchListTile(
                  key: const ValueKey('group-mute'),
                  value: details.row.muted,
                  title: Text(strings.groupMuted),
                  onChanged: _busy ? null : (on) => _run('mute', {'on': on}),
                ),
                if (widget.notifications case final notifications?)
                  ListenableBuilder(
                    listenable: notifications,
                    builder: (context, _) {
                      final conversation = PeerNotifications.groupConversation(
                        widget.group,
                      );
                      final messenger = ScaffoldMessenger.of(context);
                      return SwitchListTile(
                        key: const ValueKey('group-notification-preview'),
                        value: notifications.showMessageTextFor(conversation),
                        title: Text(strings.notificationShowText),
                        subtitle: Text(strings.notificationPrivacyHint),
                        onChanged: (show) => unawaited(
                          notifications
                              .setShowMessageTextFor(conversation, show)
                              .catchError((Object _) {
                                if (!messenger.mounted) return;
                                messenger.showSnackBar(
                                  SnackBar(
                                    content: Text(
                                      strings.notificationSettingsError,
                                    ),
                                  ),
                                );
                              }),
                        ),
                      );
                    },
                  ),
                ListenableBuilder(
                  listenable: _groups,
                  builder: (context, _) => SwitchListTile(
                    value: _groups.receipts,
                    title: Text(strings.groupReceipts),
                    onChanged: (on) => unawaited(
                      _groups.setReceipts(on).catchError((Object _) {}),
                    ),
                  ),
                ),
                if (active)
                  ListTile(
                    key: const ValueKey('group-connections'),
                    leading: const Icon(Icons.hub_outlined),
                    title: Text(strings.groupConnections),
                    subtitle: Text(
                      details.tor
                          ? strings.groupViaTor
                          : strings.groupViaContacts,
                    ),
                    onTap: _busy ? null : _connections,
                  ),
                if (active && details.canInfo) ...[
                  ListTile(
                    leading: const Icon(Icons.image_outlined),
                    title: Text(strings.profilePicture),
                    onTap: _busy ? null : _picture,
                  ),
                  ListTile(
                    leading: const Icon(Icons.wallpaper_rounded),
                    title: Text(strings.wallpaper),
                    onTap: _busy ? null : _wallpaper,
                  ),
                  SwitchListTile(
                    value: details.adminsOnly,
                    title: Text(strings.groupAdminsOnly),
                    onChanged: _busy
                        ? null
                        : (on) =>
                              _run('update', {'adminsOnly': on}, asks: true),
                  ),
                  SwitchListTile(
                    value: details.torOnly,
                    title: Text(strings.groupTorOnly),
                    onChanged: _busy || details.torOnly
                        ? null
                        : (_) => _torOnly(),
                  ),
                ] else if (details.torOnly)
                  ListTile(
                    leading: const Icon(Icons.shield_outlined),
                    title: Text(strings.groupTorOnly),
                  ),
                const Divider(),
                ListTile(
                  title: Text(
                    strings.groupMembers(details.row.members),
                    style: Theme.of(context).textTheme.titleSmall,
                  ),
                  trailing: active && details.canInvite
                      ? TextButton.icon(
                          key: const ValueKey('group-add'),
                          onPressed: _busy ? null : _invite,
                          icon: const Icon(Icons.person_add_alt_rounded),
                          label: Text(strings.groupInvite),
                        )
                      : null,
                ),
                for (final person in details.people)
                  _PersonRow(
                    hub: widget.hub,
                    person: person,
                    onTap: _busy || person.me ? null : () => _person(person),
                  ),
                const Divider(),
                ListTile(
                  key: const ValueKey('group-shared'),
                  leading: const Icon(Icons.perm_media_outlined),
                  title: Text(strings.groupShared),
                  onTap: _shared,
                ),
                ListTile(
                  key: const ValueKey('group-log'),
                  leading: const Icon(Icons.history_rounded),
                  title: Text(strings.groupLog),
                  onTap: _log,
                ),
                if (!(active && details.isOwner))
                  ListTile(
                    key: const ValueKey('group-again'),
                    leading: const Icon(Icons.group_add_outlined),
                    title: Text(strings.groupAgain),
                    onTap: _busy ? null : _again,
                  ),
                ListTile(
                  leading: const Icon(Icons.cleaning_services_outlined),
                  title: Text(strings.contactClear),
                  onTap: _busy ? null : _forget,
                ),
                ListTile(
                  key: const ValueKey('group-leave'),
                  leading: const Icon(Icons.logout_rounded),
                  title: Text(running ? strings.groupLeave : strings.groupGone),
                  onTap: _busy ? null : _leave,
                ),
                if (active && details.isOwner)
                  ListTile(
                    key: const ValueKey('group-end'),
                    leading: Icon(
                      Icons.delete_forever_outlined,
                      color: Theme.of(context).colorScheme.error,
                    ),
                    title: Text(strings.groupEnd),
                    onTap: _busy ? null : _end,
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _PersonRow extends StatelessWidget {
  const _PersonRow({
    required this.hub,
    required this.person,
    required this.onTap,
  });

  final MessengerHub hub;
  final GroupPerson person;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final strings = AppLocalizations.of(context);
    final name = hub.groups.nameOf(person.fingerprint, person.name);
    final thread = hub.thread(person.fingerprint);
    return ListTile(
      key: ValueKey('person-${person.fingerprint}'),
      leading: ProfileAvatar(
        name: name,
        avatar: thread == null || !thread.saved ? null : thread.profile.avatar,
      ),
      title: Text(name),
      subtitle: Text(
        [
          person.invited
              ? strings.groupInvited
              : groupRoleText(strings, person.role),
          if (person.restricted) strings.groupRestricted,
          if (person.suspect) strings.groupSuspect,
        ].join(' · '),
        style: person.suspect
            ? TextStyle(color: Theme.of(context).colorScheme.error)
            : null,
      ),
      onTap: onTap,
    );
  }
}

class _InfoDialog extends StatefulWidget {
  const _InfoDialog({required this.title, required this.about});

  final String title;
  final String about;

  @override
  State<_InfoDialog> createState() => _InfoDialogState();
}

class _InfoDialogState extends State<_InfoDialog> {
  late final _title = TextEditingController(text: widget.title);
  late final _about = TextEditingController(text: widget.about);

  @override
  void dispose() {
    _title.dispose();
    _about.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final strings = AppLocalizations.of(context);
    return AlertDialog(
      title: Text(strings.groupInfo),
      scrollable: true,
      content: SizedBox(
        width: 440,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            TextField(
              enableIMEPersonalizedLearning: !KeyboardPrivacyScope.of(context)
                  .enabled,
              key: const ValueKey('group-name'),
              controller: _title,
              maxLength: 80,
              onChanged: (_) => setState(() {}),
              decoration: InputDecoration(
                labelText: strings.groupName,
                prefixIcon: const Icon(Icons.group_outlined),
              ),
            ),
            const SizedBox(height: 8),
            TextField(
              enableIMEPersonalizedLearning: !KeyboardPrivacyScope.of(context)
                  .enabled,
              key: const ValueKey('group-about'),
              controller: _about,
              maxLength: 1000,
              minLines: 2,
              maxLines: 5,
              decoration: InputDecoration(
                labelText: strings.groupAbout,
                prefixIcon: const Padding(
                  padding: EdgeInsets.only(bottom: 46),
                  child: Icon(Icons.notes_rounded),
                ),
                alignLabelWithHint: true,
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(strings.cancel),
        ),
        FilledButton(
          key: const ValueKey('group-info-save'),
          onPressed: _title.text.trim().isEmpty
              ? null
              : () => Navigator.pop(context, (
                  title: _title.text.trim(),
                  about: _about.text.trim(),
                )),
          child: Text(strings.profileSave),
        ),
      ],
    );
  }
}

class _LogPage extends StatefulWidget {
  const _LogPage({required this.groups, required this.group});

  final Groups groups;
  final String group;

  @override
  State<_LogPage> createState() => _LogPageState();
}

class _LogPageState extends State<_LogPage> {
  late Future<List<GroupChange>> _changes;

  @override
  void initState() {
    super.initState();
    _changes = widget.groups.log(widget.group);
  }

  void _retry() {
    setState(() => _changes = widget.groups.log(widget.group));
  }

  @override
  Widget build(BuildContext context) {
    final strings = AppLocalizations.of(context);
    final material = MaterialLocalizations.of(context);
    return Scaffold(
      appBar: AppBar(title: Text(strings.groupLog)),
      body: FutureBuilder<List<GroupChange>>(
        future: _changes,
        builder: (context, snapshot) {
          if (snapshot.connectionState != ConnectionState.done) {
            return const Center(child: CircularProgressIndicator());
          }
          if (snapshot.hasError) {
            return Center(
              child: TextButton.icon(
                onPressed: _retry,
                icon: const Icon(Icons.refresh_rounded),
                label: Text(strings.groupLogError),
              ),
            );
          }
          final changes = snapshot.data ?? const <GroupChange>[];
          if (changes.isEmpty) {
            return Center(child: Text(strings.groupLogEmpty));
          }
          return ListView(
            children: [
              for (final change in changes)
                ListTile(
                  title: Text(groupChangeText(strings, widget.groups, change)),
                  subtitle: Text(
                    '${material.formatShortDate(change.time.toLocal())} '
                    '${material.formatTimeOfDay(TimeOfDay.fromDateTime(change.time.toLocal()))}',
                  ),
                ),
            ],
          );
        },
      ),
    );
  }
}
