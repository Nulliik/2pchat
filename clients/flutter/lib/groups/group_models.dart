import 'package:flutter/foundation.dart';

/// What the engine says about groups. It never sends keys or frames.

typedef Json = Map<String, Object?>;

List<T> _list<T>(Object? value, T Function(Json) read) => [
  for (final item in (value as List?) ?? const [])
    read((item as Map).cast<String, Object?>()),
];

List<String> _strings(Object? value) =>
    ((value as List?) ?? const []).cast<String>();

int _int(Object? value) => (value as num?)?.toInt() ?? 0;

String _text(Object? value) => value as String? ?? '';

bool _flag(Object? value) => value == true;

DateTime _time(Object? value) =>
    DateTime.fromMillisecondsSinceEpoch(_int(value));

enum GroupState { active, joining, left, banned, frozen, broken }

enum GroupRole { owner, administrator, moderator, member }

GroupRole _role(Object? value) => switch (value) {
  'OWNER' => GroupRole.owner,
  'ADMINISTRATOR' => GroupRole.administrator,
  'MODERATOR' => GroupRole.moderator,
  _ => GroupRole.member,
};

extension GroupRoleName on GroupRole {
  /// What the engine calls it.
  String get wire => name.toUpperCase();
}

/// What a member may do, as bits.
abstract final class GroupRight {
  static const postMessages = 1 << 0;
  static const postMedia = 1 << 1;
  static const addReactions = 1 << 2;
  static const editOwn = 1 << 3;
  static const deleteOwn = 1 << 4;
  static const inviteMembers = 1 << 9;
  static const postLinks = 1 << 16;
  static const member =
      postMessages |
      postMedia |
      addReactions |
      editOwn |
      deleteOwn |
      inviteMembers |
      postLinks;
}

/// A row of the list of groups.
@immutable
class GroupRow {
  GroupRow(Json json)
    : id = json['id'] as String,
      title = _text(json['title']),
      avatar = _text(json['avatar']),
      members = _int(json['members']),
      state = GroupState.values.asNameMap()[json['state']] ?? GroupState.broken,
      role = _role(json['role']),
      unread = _int(json['unread']),
      mention = _flag(json['mention']),
      muted = _flag(json['muted']),
      last = json['last'] == null
          ? null
          : GroupPost((json['last'] as Map).cast<String, Object?>()),
      time = json['time'] == null ? null : _time(json['time']),
      canPost = _flag(json['canPost']),
      canMedia = _flag(json['canMedia']);

  final String id;
  final String title;

  /// Changes with the picture; empty without one.
  final String avatar;
  final int members;
  final GroupState state;
  final GroupRole role;
  final int unread;

  /// An unread message names this user or answers one of theirs.
  final bool mention;
  final bool muted;
  final GroupPost? last;
  final DateTime? time;
  final bool canPost;
  final bool canMedia;

  bool get open =>
      state == GroupState.active ||
      state == GroupState.joining ||
      state == GroupState.frozen;
}

@immutable
class GroupPerson {
  GroupPerson(Json json)
    : fingerprint = json['fingerprint'] as String,
      name = _text(json['name']),
      role = _role(json['role']),
      invited = json['status'] == 'INVITED',
      restricted = json['status'] == 'RESTRICTED',
      rights = _int(json['rights']),
      me = _flag(json['me']),
      suspect = _flag(json['suspect']),
      reachable = _flag(json['reachable']),
      canRemove = _flag(json['canRemove']),
      canBan = _flag(json['canBan']),
      canRole = _flag(json['canRole']),
      canRestrict = _flag(json['canRestrict']);

  final String fingerprint;

  /// The name in this group, chosen by someone else.
  final String name;
  final GroupRole role;
  final bool invited;
  final bool restricted;
  final int rights;
  final bool me;

  /// Signed two messages for one place.
  final bool suspect;

  /// This device may connect to the member.
  final bool reachable;
  final bool canRemove;
  final bool canBan;
  final bool canRole;
  final bool canRestrict;

  bool get mayManage => canRemove || canBan || canRole || canRestrict;
}

/// Who may take the group over once the owner is silent for long enough.
@immutable
class GroupSuccessor {
  GroupSuccessor(Json json)
    : fingerprint = json['fingerprint'] as String,
      name = _text(json['name']),
      me = _flag(json['me']),
      days = _int(json['days']),
      from = _time(json['from']),
      ready = _flag(json['ready']);

  final String fingerprint;
  final String name;
  final bool me;
  final int days;

  /// When that will be, if the owner says nothing more.
  final DateTime from;

  /// This user may do it now.
  final bool ready;

  /// The last quarter of the time has begun, or the last week.
  bool soon(DateTime now) =>
      from.difference(now) <= Duration(days: days ~/ 4 < 7 ? days ~/ 4 : 7);
}

/// All about one group but its messages.
@immutable
class GroupDetails {
  GroupDetails(Json json)
    : row = GroupRow(json),
      about = _text(json['about']),
      wallpaper = _text(json['wallpaper']),
      dim = _int(json['dim']),
      blur = _flag(json['blur']),
      adminsOnly = _flag(json['adminsOnly']),
      torOnly = _flag(json['torOnly']),
      tor = _flag(json['tor']),
      frozen = _text(json['frozen']),
      pinned = _text(json['pinned']),
      people = _list(json['people'], GroupPerson.new),
      waiting = _int(json['waiting']),
      canReact = _flag(json['canReact']),
      canPin = _flag(json['canPin']),
      canInvite = _flag(json['canInvite']),
      canInfo = _flag(json['canInfo']),
      receipts = _flag(json['receipts']),
      successor = json['successor'] == null
          ? null
          : GroupSuccessor((json['successor'] as Map).cast<String, Object?>());

  final GroupRow row;
  final String about;
  final String wallpaper;
  final int dim;
  final bool blur;
  final bool adminsOnly;
  final bool torOnly;

  /// This user lets members who are no contacts connect over Tor.
  final bool tor;
  final String frozen;
  final String pinned;
  final List<GroupPerson> people;

  /// Wishes that the owner has yet to carry out.
  final int waiting;
  final bool canReact;
  final bool canPin;
  final bool canInvite;
  final bool canInfo;

  /// Others learn what this user has read.
  final bool receipts;
  final GroupSuccessor? successor;

  bool get canPost => row.canPost;
  bool get canMedia => row.canMedia;
  bool get isOwner => row.role == GroupRole.owner;
  GroupPerson? get me => people.where((p) => p.me).firstOrNull;
}

@immutable
class GroupInvite {
  GroupInvite(Json json)
    : id = json['id'] as String,
      from = json['from'] as String,
      title = _text(json['title']),
      about = _text(json['about']),
      avatar = _text(json['avatar']),
      members = _int(json['members']),
      torOnly = _flag(json['torOnly']),
      created = _time(json['created']);

  final String id;
  final String from;
  final String title;
  final String about;

  /// Base64.
  final String avatar;
  final int members;
  final bool torOnly;
  final DateTime created;
}

@immutable
class GroupReaction {
  GroupReaction(Json json)
    : emoji = _text(json['emoji']),
      mine = _flag(json['mine']),
      by = _strings(json['by']);

  final String emoji;
  final bool mine;
  final List<String> by;
}

@immutable
class GroupOption {
  GroupOption(Json json)
    : text = _text(json['text']),
      mine = _flag(json['mine']),
      by = _strings(json['by']),
      votes = _int(json['votes']);

  final String text;
  final bool mine;

  /// Empty in an anonymous poll.
  final List<String> by;
  final int votes;
}

@immutable
class GroupFile {
  GroupFile(Json json)
    : name = _text(json['name']),
      mime = _text(json['mime']),
      size = _int(json['size']),
      have = _int(json['have']);

  final String name;
  final String mime;
  final int size;
  final int have;

  bool get complete => have >= size;
}

enum GroupPostState { waiting, sending, sent, read }

/// A message as it is now.
@immutable
class GroupPost {
  GroupPost(Json json)
    : id = json['id'] as String,
      from = _text(json['from']),
      name = _text(json['name']),
      kind = _text(json['kind']),
      text = _text(json['text']),
      time = _time(json['time']),
      mine = _flag(json['mine']),
      edited = _flag(json['edited']),
      editedBy = _text(json['editedBy']),
      deleted = _flag(json['deleted']),
      replyTo = _text(json['replyTo']),
      replyName = _text(json['replyName']),
      replyText = _text(json['replyText']),
      replyKind = _text(json['replyKind']),
      reactions = _list(json['reactions'], GroupReaction.new),
      options = _list(json['options'], GroupOption.new),
      anonymous = _flag(json['anonymous']),
      files = _list(json['files'], GroupFile.new),
      fetching = _flag(json['fetching']),
      pinned = _flag(json['pinned']),
      state = GroupPostState.values.asNameMap()[json['state']],
      pending = _int(json['pending']),
      readBy = _strings(json['readBy']),
      canEdit = _flag(json['canEdit']),
      canDelete = _flag(json['canDelete']);

  final String id;
  final String from;
  final String name;
  final String kind;
  final String text;
  final DateTime time;
  final bool mine;
  final bool edited;

  /// Someone other than the author changed it.
  final String editedBy;
  final bool deleted;
  final String replyTo;
  final String replyName;
  final String replyText;
  final String replyKind;
  final List<GroupReaction> reactions;
  final List<GroupOption> options;
  final bool anonymous;
  final List<GroupFile> files;
  final bool fetching;
  final bool pinned;
  final GroupPostState? state;

  /// Members that have yet to confirm it.
  final int pending;
  final List<String> readBy;
  final bool canEdit;
  final bool canDelete;

  bool get isPoll => kind == 'poll';

  /// Not in the log yet.
  bool get waiting => state == GroupPostState.waiting;

  bool get mayForward =>
      !deleted &&
      !waiting &&
      !isPoll &&
      (files.isEmpty ? text.isNotEmpty : files.every((file) => file.complete));
}

/// A line of the log of a group.
@immutable
class GroupChange {
  GroupChange(Json json)
    : kind = _text(json['kind']),
      by = _text(json['by']),
      peer = _text(json['peer']),
      name = _text(json['name']),
      status = _text(json['status']),
      role = _role(json['role']),
      title = _text(json['title']),
      time = _time(json['time']);

  final String kind;
  final String by;
  final String peer;
  final String name;
  final String status;
  final GroupRole role;
  final String title;
  final DateTime time;
}
