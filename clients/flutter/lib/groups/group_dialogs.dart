import 'dart:convert';
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';

import '../l10n/app_localizations.dart';
import '../keyboard_privacy.dart';
import '../messenger/messenger_hub.dart';
import '../messenger/profile_dialog.dart';
import '../profile/picture_limits.dart';
import 'group_models.dart';
import 'groups.dart';

/// Asks whether something that cannot be undone is meant.
Future<bool> askGroup(
  BuildContext context, {
  required String title,
  required String text,
}) async =>
    await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(title),
        content: Text(text),
        scrollable: true,
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(AppLocalizations.of(context).cancel),
          ),
          FilledButton(
            key: const ValueKey('group-sure'),
            onPressed: () => Navigator.pop(context, true),
            child: Text(title),
          ),
        ],
      ),
    ) ??
    false;

/// How this user connects to members who are no contacts. Tor is marked before,
/// but nothing happens until the user joins or creates.
class GroupConnections extends StatelessWidget {
  const GroupConnections({
    super.key,
    required this.tor,
    required this.allowed,
    required this.onChanged,
  });

  final bool tor;

  /// Whether the network settings allow Tor.
  final bool allowed;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    final strings = AppLocalizations.of(context);
    return RadioGroup<bool>(
      groupValue: tor && allowed,
      onChanged: (value) => onChanged(value ?? false),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            strings.groupConnections,
            style: Theme.of(context).textTheme.titleSmall,
          ),
          RadioListTile<bool>(
            key: const ValueKey('group-tor'),
            contentPadding: EdgeInsets.zero,
            value: true,
            enabled: allowed,
            title: Text(strings.groupViaTor),
            subtitle: Text(
              allowed ? strings.groupViaTorHint : strings.groupViaTorOff,
            ),
          ),
          RadioListTile<bool>(
            key: const ValueKey('group-contacts'),
            contentPadding: EdgeInsets.zero,
            value: false,
            title: Text(strings.groupViaContacts),
            subtitle: Text(strings.groupViaContactsHint),
          ),
        ],
      ),
    );
  }
}

/// Chooses contacts; null if cancelled.
Future<List<GroupContact>?> chooseGroupContacts(
  BuildContext context,
  MessengerHub hub, {
  Set<String> without = const {},
}) => showDialog<List<GroupContact>>(
  context: context,
  builder: (_) => _ContactsDialog(hub: hub, without: without),
);

class _ContactsDialog extends StatefulWidget {
  const _ContactsDialog({required this.hub, required this.without});

  final MessengerHub hub;
  final Set<String> without;

  @override
  State<_ContactsDialog> createState() => _ContactsDialogState();
}

class _ContactsDialogState extends State<_ContactsDialog> {
  final _chosen = <String>{};

  @override
  Widget build(BuildContext context) {
    final strings = AppLocalizations.of(context);
    return AlertDialog(
      title: Text(strings.groupInvite),
      scrollable: true,
      content: GroupContactList(
        hub: widget.hub,
        without: widget.without,
        chosen: _chosen,
        onChanged: () => setState(() {}),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(strings.cancel),
        ),
        FilledButton(
          key: const ValueKey('group-invite'),
          onPressed: _chosen.isEmpty
              ? null
              : () => Navigator.pop(context, contactsOf(widget.hub, _chosen)),
          child: Text(strings.groupInvite),
        ),
      ],
    );
  }
}

List<GroupContact> contactsOf(MessengerHub hub, Set<String> chosen) => [
  for (final thread in hub.threads)
    if (thread.saved && chosen.contains(thread.peer))
      (fingerprint: thread.peer, name: _publicName(thread)),
];

/// The name until they answer the invite. The whole group sees it, so it is not
/// what this user calls the contact.
String _publicName(HubThread thread) {
  final name = _shortName(thread.profile.name);
  return name.isEmpty ? thread.peer.substring(0, 8) : name;
}

String _shortName(String name) {
  final text = name.trim();
  return text.characters.take(60).toString();
}

class GroupContactList extends StatelessWidget {
  const GroupContactList({
    super.key,
    required this.hub,
    required this.chosen,
    required this.onChanged,
    this.without = const {},
  });

  final MessengerHub hub;
  final Set<String> without;
  final Set<String> chosen;
  final VoidCallback onChanged;

  @override
  Widget build(BuildContext context) {
    final contacts = [
      for (final thread in hub.threads)
        if (thread.saved && !without.contains(thread.peer)) thread,
    ];
    if (contacts.isEmpty) {
      return Text(AppLocalizations.of(context).groupNoContacts);
    }
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (final contact in contacts)
          CheckboxListTile(
            key: ValueKey('group-contact-${contact.peer}'),
            contentPadding: EdgeInsets.zero,
            value: chosen.contains(contact.peer),
            secondary: ProfileAvatar(
              name: contact.title,
              avatar: contact.profile.avatar,
            ),
            title: Text(contact.title),
            onChanged: (on) {
              on ?? false
                  ? chosen.add(contact.peer)
                  : chosen.remove(contact.peer);
              onChanged();
            },
          ),
      ],
    );
  }
}

/// Creates a group; returns its ID. [people] are marked before if they are
/// contacts.
Future<String?> showNewGroup(
  BuildContext context,
  MessengerHub hub, {
  String title = '',
  String about = '',
  Set<String> people = const {},
}) => Navigator.of(context).push<String>(
  MaterialPageRoute(
    fullscreenDialog: true,
    builder: (_) => _NewGroupPage(
      hub: hub,
      title: title,
      about: about,
      people: people,
    ),
  ),
);

class _NewGroupPage extends StatefulWidget {
  const _NewGroupPage({
    required this.hub,
    required this.title,
    required this.about,
    required this.people,
  });

  final MessengerHub hub;
  final String title;
  final String about;
  final Set<String> people;

  @override
  State<_NewGroupPage> createState() => _NewGroupPageState();
}

class _NewGroupPageState extends State<_NewGroupPage> {
  late final _title = TextEditingController(text: widget.title);
  late final _about = TextEditingController(text: widget.about);
  late final _name = TextEditingController(text: widget.hub.ownProfile.name);
  late final _chosen = {
    for (final thread in widget.hub.threads)
      if (thread.saved && widget.people.contains(thread.peer)) thread.peer,
  };
  late final _strangers = widget.people.length - _chosen.length;
  bool _tor = true;
  bool _busy = false;
  bool _failed = false;

  @override
  void dispose() {
    _title.dispose();
    _about.dispose();
    _name.dispose();
    super.dispose();
  }

  Future<void> _create() async {
    setState(() {
      _busy = true;
      _failed = false;
    });
    try {
      final groups = widget.hub.groups;
      final id = await groups.create(
        _title.text.trim(),
        about: _about.text.trim(),
        name: _name.text.trim(),
        tor: _tor && groups.torAllowed,
        people: contactsOf(widget.hub, _chosen),
      );
      if (mounted) Navigator.pop(context, id);
    } catch (_) {
      if (mounted) {
        setState(() {
          _busy = false;
          _failed = true;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final strings = AppLocalizations.of(context);
    final ready = _title.text.trim().isNotEmpty && _name.text.trim().isNotEmpty;
    return Scaffold(
      appBar: AppBar(title: Text(strings.groupNew)),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 560),
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(20),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  TextField(
                    enableIMEPersonalizedLearning:
                        !KeyboardPrivacyScope.of(context).enabled,
                    key: const ValueKey('group-name'),
                    controller: _title,
                    autofocus: true,
                    maxLength: 80,
                    onChanged: (_) => setState(() {}),
                    decoration: InputDecoration(labelText: strings.groupName),
                  ),
                  TextField(
                    enableIMEPersonalizedLearning:
                        !KeyboardPrivacyScope.of(context).enabled,
                    key: const ValueKey('group-about'),
                    controller: _about,
                    maxLength: 1000,
                    minLines: 1,
                    maxLines: 4,
                    decoration: InputDecoration(labelText: strings.groupAbout),
                  ),
                  TextField(
                    enableIMEPersonalizedLearning:
                        !KeyboardPrivacyScope.of(context).enabled,
                    key: const ValueKey('group-my-name'),
                    controller: _name,
                    maxLength: 48,
                    onChanged: (_) => setState(() {}),
                    decoration: InputDecoration(labelText: strings.groupMyName),
                  ),
                  const SizedBox(height: 12),
                  Text(
                    strings.groupPeople,
                    style: Theme.of(context).textTheme.titleSmall,
                  ),
                  GroupContactList(
                    hub: widget.hub,
                    chosen: _chosen,
                    onChanged: () => setState(() {}),
                  ),
                  if (_strangers > 0) Text(strings.groupStrangers(_strangers)),
                  const SizedBox(height: 12),
                  GroupConnections(
                    tor: _tor,
                    allowed: widget.hub.groups.torAllowed,
                    onChanged: (tor) => setState(() => _tor = tor),
                  ),
                  const SizedBox(height: 12),
                  Text(
                    strings.groupPrivacyHint,
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                  if (_failed)
                    Text(
                      strings.groupActionError,
                      style: TextStyle(
                        color: Theme.of(context).colorScheme.error,
                      ),
                    ),
                  const SizedBox(height: 16),
                  FilledButton(
                    key: const ValueKey('group-create'),
                    onPressed: ready && !_busy ? _create : null,
                    child: Text(strings.create),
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

/// Shows an invite; returns the group if the user joined it.
Future<String?> showGroupInvite(
  BuildContext context,
  MessengerHub hub,
  GroupInvite invite,
) => showDialog<String>(
  context: context,
  builder: (_) => _InviteDialog(hub: hub, invite: invite),
);

class _InviteDialog extends StatefulWidget {
  const _InviteDialog({required this.hub, required this.invite});

  final MessengerHub hub;
  final GroupInvite invite;

  @override
  State<_InviteDialog> createState() => _InviteDialogState();
}

class _InviteDialogState extends State<_InviteDialog> {
  late final Future<Uint8List?> _avatar = _loadAvatar();

  /// A contact sent it, so it is checked before it is decoded.
  Future<Uint8List?> _loadAvatar() async {
    final text = widget.invite.avatar;
    if (text.isEmpty) return null;
    try {
      final bytes = base64Decode(text);
      return await pictureFits(bytes) ? bytes : null;
    } on FormatException {
      return null;
    }
  }

  late final _name = TextEditingController(text: widget.hub.ownProfile.name);
  bool _tor = true;
  bool _busy = false;
  bool _failed = false;

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  Future<void> _run(Future<String?> Function() action) async {
    setState(() {
      _busy = true;
      _failed = false;
    });
    try {
      final id = await action();
      if (mounted) Navigator.pop(context, id);
    } catch (_) {
      if (mounted) {
        setState(() {
          _busy = false;
          _failed = true;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final strings = AppLocalizations.of(context);
    final groups = widget.hub.groups;
    final invite = widget.invite;
    final name = _name.text.trim();
    return AlertDialog(
      title: Text(strings.groupInviteTitle),
      scrollable: true,
      content: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              FutureBuilder(
                future: _avatar,
                builder: (context, snapshot) => ProfileAvatar(
                  name: invite.title,
                  avatar: snapshot.data,
                  radius: 28,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  strings.groupInviteFrom(
                    groups.nameOf(invite.from, ''),
                    invite.title,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Text(strings.groupMembers(invite.members)),
          if (invite.about.isNotEmpty) Text(invite.about),
          if (invite.torOnly) Text(strings.groupTorOnly),
          const SizedBox(height: 8),
          TextField(
            enableIMEPersonalizedLearning:
                !KeyboardPrivacyScope.of(context).enabled,
            key: const ValueKey('group-my-name'),
            controller: _name,
            maxLength: 48,
            onChanged: (_) => setState(() {}),
            decoration: InputDecoration(labelText: strings.groupMyName),
          ),
          const SizedBox(height: 8),
          GroupConnections(
            tor: _tor,
            allowed: groups.torAllowed,
            onChanged: (tor) => setState(() => _tor = tor),
          ),
          const SizedBox(height: 8),
          Text(
            strings.groupPrivacyHint,
            style: Theme.of(context).textTheme.bodySmall,
          ),
          if (_failed)
            Text(
              strings.groupActionError,
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
        ],
      ),
      actions: [
        TextButton(
          key: const ValueKey('group-decline'),
          onPressed: _busy || name.isEmpty
              ? null
              : () => _run(() async {
                  await groups.decline(invite, name: name);
                  return null;
                }),
          child: Text(strings.groupDecline),
        ),
        FilledButton(
          key: const ValueKey('group-join'),
          onPressed: _busy || name.isEmpty
              ? null
              : () => _run(
                  () => groups.accept(
                    invite,
                    name: name,
                    tor: _tor && groups.torAllowed,
                  ),
                ),
          child: Text(strings.groupJoin),
        ),
      ],
    );
  }
}
