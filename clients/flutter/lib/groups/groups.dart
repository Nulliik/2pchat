import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as path;

import '../engine/engine_native.dart';
import '../engine/engine_service.dart';
import '../messenger/messenger_hub.dart';
import '../peer/history_cipher.dart';
import '../peer/peer_routes.dart';
import '../pictures/outgoing_photo.dart';
import '../profile/picture_limits.dart';
import '../profile/preview_profile.dart';
import '../profile/sealed_text.dart';
import 'group_models.dart';

/// The groups of this user. The engine keeps and delivers them; this asks for
/// what is shown.
class Groups extends ChangeNotifier {
  Groups(this.hub);

  final MessengerHub hub;
  final _changes = StreamController<String>.broadcast();
  final _typing = <String, Map<String, DateTime>>{};
  final _pictures = <String, Future<Uint8List?>>{};
  late final _receipts = _Choice(hub.profile, 'groups-receipts-off');
  StreamSubscription<EngineEvent>? _events;
  Timer? _delay;
  bool _closed = false;

  /// Called about a message that is new here.
  void Function(String group, String event)? onIncoming;

  /// False if the key of the groups cannot be read.
  bool on = false;

  /// Groups whose store cannot be read.
  int damaged = 0;
  List<GroupRow> rows = const [];
  List<GroupInvite> invites = const [];

  EngineService get _engine => hub.engine;

  /// Emits a group whenever something in it changed.
  Stream<String> get changed => _changes.stream;

  GroupRow? row(String group) => rows.where((r) => r.id == group).firstOrNull;

  /// Opens the groups before anything connects. They stay off if their key
  /// cannot be read: another one would lose them.
  Future<void> open() async {
    _events = _engine.messages.listen((event) {
      if (event is GroupEvent) _onEvent(event);
    });
    try {
      await _receipts.load();
      final key = await GroupKey(hub.profile).load();
      await _engine.group('groupsOpen', {'groupKey': key});
      await refresh();
    } catch (_) {
      on = false;
    }
  }

  void _onEvent(GroupEvent event) {
    switch (event.kind) {
      case GroupEventKind.typing:
        final peers = _typing[event.group] ??= {};
        if (event.typing) {
          peers[event.peer] = DateTime.now();
        } else {
          peers.remove(event.peer);
        }
        notifyListeners();
        return;
      case GroupEventKind.message:
        if (!(row(event.group)?.muted ?? false)) {
          onIncoming?.call(event.group, event.id);
        }
      case GroupEventKind.invite:
        onIncoming?.call('', '');
      case GroupEventKind.changed ||
          GroupEventKind.gone ||
          GroupEventKind.failed:
    }
    if (!_changes.isClosed) _changes.add(event.group);
    // Many changes come together.
    _delay ??= Timer(const Duration(milliseconds: 60), () {
      _delay = null;
      unawaited(refresh().catchError((Object _) {}));
    });
  }

  Future<void> refresh() async {
    if (_closed) return;
    final reply = ((await _engine.group('groups'))['groups'] as Map)
        .cast<String, Object?>();
    on = reply['on'] == true;
    damaged = (reply['damaged'] as num?)?.toInt() ?? 0;
    rows = [
      for (final row in reply['groups'] as List)
        GroupRow((row as Map).cast<String, Object?>()),
    ];
    invites = [
      for (final invite in reply['invites'] as List)
        GroupInvite((invite as Map).cast<String, Object?>()),
    ];
    if (!_closed) notifyListeners();
  }

  /// Who writes now, by name.
  List<String> typing(String group) {
    final limit = DateTime.now().subtract(const Duration(seconds: 10));
    final peers = _typing[group];
    if (peers == null) return const [];
    peers.removeWhere((_, at) => at.isBefore(limit));
    return [for (final peer in peers.keys) nameOf(peer, '')];
  }

  /// What this user calls someone, or what the group does.
  String nameOf(String fingerprint, String inGroup) {
    if (fingerprint == hub.fingerprint) return inGroup;
    final thread = hub.thread(fingerprint);
    if (thread != null && thread.saved) return thread.title;
    return inGroup.isEmpty && fingerprint.length > 8
        ? '${fingerprint.substring(0, 8)}…'
        : inGroup;
  }

  Future<GroupDetails> details(String group) async => GroupDetails(
    ((await _engine.group('group', {'group': group}))['group'] as Map)
        .cast<String, Object?>(),
  );

  static ({List<GroupPost> posts, bool more}) _page(Json reply) => (
    posts: [
      for (final post in (reply['posts'] as List?) ?? const [])
        GroupPost((post as Map).cast<String, Object?>()),
    ],
    more: reply['more'] == true,
  );

  /// Messages before one, or the last ones; the oldest first.
  Future<({List<GroupPost> posts, bool more})> posts(
    String group, {
    String before = '',
    int limit = 40,
  }) async => _page(
    await _engine.group('groupPosts', {
      'group': group,
      'event': before,
      'limit': limit,
    }),
  );

  Future<({List<GroupPost> posts, bool more})> around(
    String group,
    String event,
  ) async => _page(
    await _engine.group('groupPostsAround', {
      'group': group,
      'event': event,
      'limit': 60,
    }),
  );

  Future<List<GroupPost>> search(String group, String text) async =>
      _page(await _engine.group('groupSearch', {'group': group, 'text': text}))
          .posts;

  Future<List<GroupChange>> log(String group) async => [
    for (final change
        in ((await _engine.group('groupLog', {'group': group}))['changes']
                as List?) ??
            const [])
      GroupChange((change as Map).cast<String, Object?>()),
  ];

  /// Reads the post named by an incoming notification event.
  Future<GroupPost?> post(String group, String event) async {
    if (event.isEmpty) return null;
    final page = await around(group, event);
    return page.posts.where((post) => post.id == event).firstOrNull;
  }

  /// Runs an action and returns the event it made, if any.
  Future<String> run(
    String group,
    String action, [
    Json args = const {},
  ]) async =>
      (await _engine.group('groupDo', {
            'group': group,
            'do': {'do': action, ...args},
          }))['id']
          as String? ??
      '';

  Future<void> sendText(String group, String text, {String replyTo = ''}) =>
      run(group, 'text', {'text': text, 'event': replyTo});

  /// Sends what is stored here already, for example a voice message, and drops
  /// that copy.
  Future<void> sendStored(
    String group,
    String meta, {
    String caption = '',
  }) async {
    await _sendStored(group, meta, caption: caption);
  }

  Future<String> sendStoredWithId(
    String group,
    String meta, {
    String caption = '',
  }) async {
    final result = await _sendStored(group, meta, caption: caption);
    return result['id'] as String? ?? '';
  }

  Future<Json> _sendStored(
    String group,
    String meta, {
    required String caption,
  }) async {
    final result = await _engine.groupFile('groupDo', {
      'group': group,
      'do': {
        'do': 'media',
        'text': caption,
        'files': [
          {'meta': meta, 'peer': hub.fingerprint, 'outgoing': true},
        ],
      },
    });
    await _engine
        .deleteFile(hub.fingerprint, meta, outgoing: true)
        .catchError((Object _) {});
    return result;
  }

  Future<void> sendFiles(
    String group,
    List<Json> files, {
    String caption = '',
  }) async {
    final outgoing = <Json>[];
    for (final file in files) {
      if (file case {'path': final String source, 'name': final String name}) {
        final photo = await outgoingPhoto(source, name);
        if (photo != null) {
          final converted = Json.of(file)..remove('path');
          converted['name'] = photo.name;
          converted['data'] = base64Encode(photo.bytes);
          outgoing.add(converted);
          continue;
        }
      }
      outgoing.add(file);
    }
    await _engine.groupFile('groupDo', {
      'group': group,
      'do': {'do': 'media', 'text': caption, 'files': outgoing},
    });
  }

  Future<String> create(
    String title, {
    required String name,
    required bool tor,
    required List<GroupContact> people,
    String about = '',
  }) async {
    final id =
        (await _engine.group('groupCreate', {
              'name': name,
              'enabled': tor,
              'info': {'Title': title, 'About': about},
              'people': _people(people),
            }))['id']
            as String;
    await refresh();
    return id;
  }

  Future<void> invite(String group, List<GroupContact> people) =>
      run(group, 'invite', {'people': _people(people)});

  static List<Json> _people(List<GroupContact> people) => [
    for (final person in people)
      {'fingerprint': person.fingerprint, 'name': person.name},
  ];

  Future<String> accept(
    GroupInvite invite, {
    required String name,
    required bool tor,
  }) async {
    final id =
        (await _engine.group('groupAccept', {
              'id': invite.id,
              'name': name,
              'enabled': tor,
            }))['id']
            as String;
    await refresh();
    return id;
  }

  Future<void> decline(GroupInvite invite, {required String name}) async {
    await _engine.group('groupDecline', {'id': invite.id, 'name': name});
    await refresh();
  }

  Future<void> read(String group, String event) =>
      run(group, 'read', {'event': event, 'on': receipts});

  /// Whether members learn what this user has read.
  bool get receipts => !_receipts.set;

  Future<void> setReceipts(bool on) async {
    await _receipts.save(!on);
    notifyListeners();
  }

  /// Whether Tor may be offered to members who are no contacts.
  bool get torAllowed => hub.network.mode.allows(PeerRoute.tor);

  /// The picture or the wallpaper of a group; [mark] names the present one.
  Future<Uint8List?> picture(
    String group,
    String mark, {
    bool wallpaper = false,
  }) {
    if (mark.isEmpty) return Future.value();
    if (_pictures.length > 64) _pictures.clear();
    return _pictures['$group/$wallpaper/$mark'] ??= () async {
      try {
        final reply = await _engine.group('groupPicture', {
          'group': group,
          'kind': wallpaper ? 'wallpaper' : 'avatar',
        });
        final bytes = engineBytes(reply['data']);
        return await pictureFits(bytes) ? bytes : null;
      } on EngineFailure {
        return null;
      }
    }();
  }

  /// The content of an attachment that is here, if it is a picture.
  Future<Uint8List?> file(
    String group,
    String event,
    int index, {
    bool sticker = false,
  }) async {
    try {
      final reply = await _engine.groupFile('groupFileRead', {
        ...GroupFileRef(group, event, index).args,
        if (sticker) 'kind': 'sticker',
      });
      final bytes = engineBytes(reply['data']);
      return await pictureFits(bytes) ? bytes : null;
    } on EngineFailure {
      return null;
    }
  }

  Future<void> export(String group, String event, int index, String target) =>
      _engine.groupFile('groupFileExport', {
        ...GroupFileRef(group, event, index).args,
        'path': target,
      });

  void close() {
    _closed = true;
    _delay?.cancel();
    unawaited(_events?.cancel());
    unawaited(_changes.close());
  }
}

typedef GroupContact = ({String fingerprint, String name});

/// Seals the groups on this device. An unreadable key is never replaced.
class GroupKey {
  const GroupKey(this._profile);

  final PreviewProfile _profile;
  static const _cipher = HistoryCipher();
  static const _scope = 'group-key-v1';

  /// Base64 of 32 bytes.
  Future<String> load() async {
    final root = await _profile.directory();
    final file = File(path.join(root.path, 'group-key'));
    if (await file.exists()) {
      if (await file.length() > 4096) throw const FormatException('size');
      final key = await _cipher.open(
        _scope,
        Uint8List.fromList(await file.readAsBytes()),
      );
      if (base64Decode(key).length != 32) throw const FormatException('size');
      return key;
    }
    final random = Random.secure();
    final key = base64Encode([
      for (var i = 0; i < 32; i++) random.nextInt(256),
    ]);
    final sealed = await _cipher.seal(_scope, key, create: true);
    final tmp = File('${file.path}.tmp');
    await tmp.writeAsBytes(sealed, flush: true);
    await tmp.rename(file.path);
    return key;
  }
}

/// One choice of the user, kept sealed.
class _Choice {
  _Choice(this._profile, this._name);

  final PreviewProfile _profile;
  final String _name;
  bool set = false;

  Future<SealedText> get _file async => SealedText(
    File(path.join((await _profile.directory()).path, _name)),
    'choice-v1/$_name',
  );

  Future<void> load() async => set = await (await _file).load() == '1';

  Future<void> save(bool value) async {
    await (await _file).save(value ? '1' : '0');
    set = value;
  }
}
