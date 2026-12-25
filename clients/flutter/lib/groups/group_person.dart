import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../l10n/app_localizations.dart';
import '../messenger/contact_menu.dart';
import '../messenger/messenger_hub.dart';
import '../messenger/profile_dialog.dart';
import '../messenger/shared_items.dart';
import '../peer/peer_message_store.dart';
import 'group_dialogs.dart';
import 'group_models.dart';
import 'group_shared.dart';
import 'group_text.dart';
import 'groups.dart';

/// What to do after a page about a group is closed.
sealed class GroupDetailsResult {
  const GroupDetailsResult();
}

/// The group is gone from this device.
class GroupIsGone extends GroupDetailsResult {
  const GroupIsGone();
}

/// Opens the chat with a contact, at a message if there is one.
class OpenPeer extends GroupDetailsResult {
  const OpenPeer(this.peer, [this.message]);
  final String peer;
  final PeerMessage? message;
}

class OpenGroup extends GroupDetailsResult {
  const OpenGroup(this.group);
  final String group;
}

class OpenPost extends GroupDetailsResult {
  const OpenPost(this.event);
  final String event;
}

/// Runs an action and tells the user what became of it. Someone who is not the
/// owner only asks for it.
Future<bool> runGroupAction(
  BuildContext context,
  Groups groups,
  String group,
  String action,
  Json args, {
  required bool asks,
}) async {
  final strings = AppLocalizations.of(context);
  final messenger = ScaffoldMessenger.of(context);
  try {
    await groups.run(group, action, args);
    if (asks) {
      messenger.showSnackBar(SnackBar(content: Text(strings.groupActionWaits)));
    }
    return true;
  } catch (_) {
    messenger.showSnackBar(SnackBar(content: Text(strings.groupActionError)));
    return false;
  }
}

/// The card of a member: the files of the conversation with a contact, or what
/// someone else sent in the group.
Future<GroupDetailsResult?> showGroupPerson(
  BuildContext context, {
  required MessengerHub hub,
  required String group,
  required String fingerprint,
  required String name,
}) async {
  final result = await Navigator.of(context).push<Object>(
    MaterialPageRoute(
      builder: (_) => _GroupPersonPage(
        hub: hub,
        group: group,
        fingerprint: fingerprint,
        name: name,
      ),
    ),
  );
  return switch (result) {
    final GroupDetailsResult result => result,
    final PeerMessage message => OpenPeer(fingerprint, message),
    final String event => OpenPost(event),
    _ => null,
  };
}

class _GroupPersonPage extends StatefulWidget {
  const _GroupPersonPage({
    required this.hub,
    required this.group,
    required this.fingerprint,
    required this.name,
  });

  final MessengerHub hub;
  final String group;
  final String fingerprint;

  /// In the group, also of someone who left.
  final String name;

  @override
  State<_GroupPersonPage> createState() => _GroupPersonPageState();
}

class _GroupPersonPageState extends State<_GroupPersonPage> {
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

  /// Null once they left.
  GroupPerson? get _person => _details?.people
      .where((person) => person.fingerprint == widget.fingerprint)
      .firstOrNull;

  Future<void> _run(String action, Json args, {bool asks = true}) async {
    setState(() => _busy = true);
    await runGroupAction(context, _groups, widget.group, action, {
      'peer': widget.fingerprint,
      ...args,
    }, asks: asks && !(_details?.isOwner ?? true));
    if (mounted) setState(() => _busy = false);
  }

  Future<void> _sure(
    String title,
    String text,
    String action, {
    bool asks = true,
  }) async {
    if (await askGroup(context, title: title, text: text) && mounted) {
      await _run(action, const {}, asks: asks);
    }
  }

  Future<void> _restrict(GroupPerson person) async {
    final rights = await showDialog<int>(
      context: context,
      builder: (_) => _RightsDialog(rights: person.rights),
    );
    if (rights != null && mounted) await _run('restrict', {'rights': rights});
  }

  List<Widget> _menu(AppLocalizations strings, String name) {
    final details = _details;
    final person = _person;
    Widget item(String action, String label, VoidCallback run) => MenuItemButton(
      key: ValueKey('person-$action'),
      onPressed: _busy ? null : run,
      child: Text(label),
    );
    return [
      item(
        'copy',
        strings.groupCopyFingerprint,
        () => Clipboard.setData(ClipboardData(text: widget.fingerprint)),
      ),
      if (details != null && person != null) ...[
        if (person.canRole && !person.invited)
          for (final role in [
            if (details.isOwner) GroupRole.administrator,
            GroupRole.moderator,
            GroupRole.member,
          ])
            if (role != person.role)
              item(
                role.name,
                '${strings.groupRole}: ${groupRoleText(strings, role)}',
                () => _run('role', {'role': role.wire}),
              ),
        if (person.canRestrict && !person.invited)
          item('restrict', strings.groupRestrict, () => _restrict(person)),
        if (details.row.state == GroupState.active &&
            details.isOwner &&
            !person.invited &&
            !person.restricted)
          item(
            'transfer',
            strings.groupTransfer,
            () => _sure(
              strings.groupTransfer,
              '$name\n\n${strings.groupTransferHint}',
              'transfer',
              asks: false,
            ),
          ),
        if (person.canRemove)
          item(
            'remove',
            strings.groupRemove,
            () => _sure(strings.groupRemove, name, 'remove'),
          ),
        if (person.canBan)
          item('ban', strings.groupBan, () => _sure(strings.groupBan, name, 'ban')),
      ],
    ];
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.hub,
    builder: (context, _) {
      final strings = AppLocalizations.of(context);
      final colors = Theme.of(context).colorScheme;
      final peer = widget.fingerprint;
      final person = _person;
      final name = _groups.nameOf(peer, person?.name ?? widget.name);
      final thread = widget.hub.thread(peer);
      final contact = thread?.saved ?? false;
      final profile = contact ? thread!.profile : null;
      final state = [
        if (person != null)
          person.invited
              ? strings.groupInvited
              : groupRoleText(strings, person.role),
        if (person?.restricted ?? false) strings.groupRestricted,
        if (person?.suspect ?? false) strings.groupSuspect,
      ].join(' · ');
      return DefaultTabController(
        length: SharedKind.values.length,
        child: Scaffold(
          appBar: AppBar(
            title: Text(strings.contactDetails),
            actions: [
              IconButton(
                key: const ValueKey('details-fingerprint'),
                tooltip: strings.contactFingerprint,
                onPressed: () => showFingerprint(context, widget.hub, peer),
                icon: Icon(
                  thread?.verified ?? false
                      ? Icons.verified_rounded
                      : Icons.fingerprint_rounded,
                ),
              ),
              MenuAnchor(
                builder: (context, menu, _) => IconButton(
                  key: const ValueKey('person-menu'),
                  tooltip: strings.contactMenu,
                  onPressed: menu.open,
                  icon: const Icon(Icons.more_vert_rounded),
                ),
                menuChildren: _menu(strings, name),
              ),
            ],
          ),
          body: SafeArea(
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 760),
                child: NestedScrollView(
                  headerSliverBuilder: (context, _) => [
                    SliverToBoxAdapter(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          ListTile(
                            contentPadding: const EdgeInsets.symmetric(
                              horizontal: 20,
                              vertical: 8,
                            ),
                            leading: ProfileAvatar(
                              name: name,
                              avatar: profile?.avatar,
                              radius: 24,
                            ),
                            title: Text(name),
                            subtitle: state.isEmpty
                                ? null
                                : Text(
                                    state,
                                    style: person?.suspect ?? false
                                        ? TextStyle(color: colors.error)
                                        : null,
                                  ),
                          ),
                          if (profile != null && profile.about.isNotEmpty)
                            Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 20,
                              ),
                              child: Text(profile.about),
                            ),
                          Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 20,
                              vertical: 8,
                            ),
                            child: contact
                                ? FilledButton.icon(
                                    key: const ValueKey('person-chat'),
                                    onPressed: () => Navigator.pop<Object>(
                                      context,
                                      OpenPeer(peer),
                                    ),
                                    icon: const Icon(
                                      Icons.chat_bubble_outline_rounded,
                                    ),
                                    label: Text(strings.groupOpenChat),
                                  )
                                : Text(strings.groupNotContact),
                          ),
                        ],
                      ),
                    ),
                  ],
                  body: Column(
                    children: [
                      TabBar(
                        tabs: [
                          Tab(text: strings.sharedMedia),
                          Tab(text: strings.sharedFiles),
                          Tab(text: strings.sharedLinks),
                          Tab(text: strings.sharedVoice),
                        ],
                      ),
                      Expanded(
                        child: TabBarView(
                          children: [
                            for (final kind in SharedKind.values)
                              contact
                                  ? SharedItems(
                                      key: ValueKey('peer-${kind.name}'),
                                      hub: widget.hub,
                                      peer: peer,
                                      kind: kind,
                                    )
                                  : GroupSharedList(
                                      key: ValueKey('group-${kind.name}'),
                                      groups: _groups,
                                      group: widget.group,
                                      kind: kind,
                                      from: peer,
                                    ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      );
    },
  );
}

class _RightsDialog extends StatefulWidget {
  const _RightsDialog({required this.rights});

  final int rights;

  @override
  State<_RightsDialog> createState() => _RightsDialogState();
}

class _RightsDialogState extends State<_RightsDialog> {
  late int _rights = widget.rights & GroupRight.member;

  @override
  Widget build(BuildContext context) {
    final strings = AppLocalizations.of(context);
    Widget row(String label, int right) => CheckboxListTile(
      key: ValueKey('right-$right'),
      value: _rights & right != 0,
      title: Text(label),
      onChanged: (on) => setState(
        () => _rights = on ?? false ? _rights | right : _rights & ~right,
      ),
    );
    return AlertDialog(
      title: Text(strings.groupRestrict),
      scrollable: true,
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          row(strings.groupRightMessages, GroupRight.postMessages),
          row(strings.groupRightMedia, GroupRight.postMedia),
          row(strings.groupRightLinks, GroupRight.postLinks),
          row(strings.groupRightReactions, GroupRight.addReactions),
          row(strings.groupInvite, GroupRight.inviteMembers),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(strings.cancel),
        ),
        FilledButton(
          key: const ValueKey('rights-save'),
          onPressed: () => Navigator.pop(context, _rights),
          child: Text(strings.profileSave),
        ),
      ],
    );
  }
}
