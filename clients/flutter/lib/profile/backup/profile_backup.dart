import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as path;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../../chat/sqlite_chat_store.dart';
import '../../peer/history_cipher.dart';
import '../../peer/native_peer_api.dart';
import '../../peer/peer_history_database.dart';
import '../../peer/peer_message_store.dart';
import '../contact_book.dart';
import '../preview_profile.dart';
import '../profile_database.dart';
import '../sealed_text.dart';

/// What the device sealed can be opened only on that device. A backup holds it
/// open, together with the place each value is bound to, and is itself sealed as a
/// whole with the password; see pkg/backup. The other device seals it again.
///
/// The engine writes and reads the file and adds its own state and the identity.

/// Takes the entries of a backup in order.
abstract interface class BackupSink {
  Future<void> begin(String name);
  Future<void> add(Uint8List data);
}

/// Gives the entries of a backup in order.
abstract interface class BackupSource {
  /// The next entry, or null after the last one of a whole backup.
  Future<String?> next();

  /// The next data of the entry, or null at its end.
  Future<Uint8List?> read();

  /// Lets the engine take the entry, one of its own.
  Future<void> keep(String name);
}

/// The entries of the engine begin with this.
const enginePrefix = 'state/';

const _rows = 'rows/';
const _sealed = 'sealed/';
const _pieces = 'pieces/';
const _plain = 'plain/';

const historyFile = 'peer_history.sqlite3';
const contactsFile = 'peer_contacts.sqlite3';
const localChatsFile = 'local_chats.sqlite3';

/// The latest layout of each database that this version can read.
const backupLayouts = {
  historyFile: PeerHistoryDatabase.version,
  contactsFile: ContactBook.version,
  localChatsFile: SqliteChatStore.version,
};

/// Not a backup that this version can read.
const backupFailure = PeerFailure('backup');

const _maxSmallFile = 1 << 21;
const _maxLine = 1 << 20;

/// A small file of the profile: how it is kept, and what it is bound to.
typedef _SmallFile = ({String kind, String? scope});

final _hexFingerprint = RegExp(r'^[0-9a-f]{64}$');
final _fileName = RegExp(r'^[A-Za-z0-9_-]{1,160}$');

/// What the file [name] of the profile is, or null if it is not for a backup: a
/// file of this device only, such as the code of the screen, or an unknown one.
_SmallFile? _smallFile(String name, String owner) {
  _SmallFile pieces(String scope) => (kind: _pieces, scope: scope);
  final parts = name.split('/');
  switch (parts) {
    case ['group-key']:
      return (kind: _sealed, scope: 'group-key-v1');
    case ['route-key-yggdrasil']:
      return (kind: _sealed, scope: 'route-key/yggdrasil');
    case ['route-key-tor']:
      return (kind: _sealed, scope: 'route-key/tor');
    case ['network-settings']:
      return pieces('network-settings');
    case ['saved-gifs']:
      return pieces('gifs/index');
    case ['groups-receipts-off']:
      return pieces('choice-v1/groups-receipts-off');
    case ['profiles-shown', 'self']:
      return pieces('profile/self');
    case ['profiles-shown', final peer] when _hexFingerprint.hasMatch(peer):
      return pieces('profile/${_fingerprint(peer)}');
    case ['wallpapers', final peer] when _hexFingerprint.hasMatch(peer):
      return pieces('wallpaper/${_fingerprint(peer)}');
    case ['sticker-packs', final key] when _fileName.hasMatch(key):
      return pieces('stickers/$key');
    case ['conversation-preferences', final file]:
      final key = path.basenameWithoutExtension(file);
      if (!_fileName.hasMatch(key)) return null;
      final of = key.startsWith('local-') ? 'local' : owner;
      return switch (path.extension(file)) {
        '.draft' => pieces('conversation-draft-v1/$of/$key'),
        '.pin' => (kind: _plain, scope: null),
        _ => null,
      };
    case [
      'ui_preferences.json' ||
          'introduced' ||
          'contact-choices.json' ||
          'tor-bridges.json' ||
          'engine-routes.json' ||
          'peer-notifications-show-text' ||
          'peer-notifications-quick-reply' ||
          'peer-notifications-conversations.json',
    ]:
      return (kind: _plain, scope: null);
  }
  return null;
}

String _fingerprint(String hex) => base64Encode([
  for (var i = 0; i < hex.length; i += 2)
    int.parse(hex.substring(i, i + 2), radix: 16),
]);

/// Writes the profile in [folder] to [sink], and returns how many messages could
/// not be read and are left out. [onMessages] tells how many were written.
Future<int> writeProfile(
  Directory folder,
  BackupSink sink, {
  required String owner,
  required Database history,
  required Database localChats,
  HistoryCipher cipher = const HistoryCipher(),
  void Function(int count)? onMessages,
}) async {
  final writer = _Writer(sink, cipher, onMessages);
  await for (final entry in folder.list(recursive: true, followLinks: false)) {
    if (entry is! File) continue;
    final name = path
        .split(path.relative(entry.path, from: folder.path))
        .join('/');
    final known = _smallFile(name, owner);
    if (known != null) await writer.file(name, entry, known);
  }

  final peers = <String, String>{};
  await writer.database(
    history,
    historyFile,
    {
      'peer_index': (row) {
        final id = row['id'] as String;
        return {'sealed': peerIndexScope(id)};
      },
      'profile_owner': (_) => {'sealed': profileOwnerScope},
      'peer_message': (row) {
        final peer = peers[row['peer']];
        // Its peer became known while the backup was written.
        if (peer == null) return null;
        final id = row['message_id'] as String;
        final outgoing = row['outgoing'] == 1;
        final scope = '$owner/$peer/${outgoing ? 'out' : 'in'}/$id';
        return {
          'encrypted_body': scope,
          'sealed_reply': '$scope/reply',
          'sealed_reactions': '$scope/reactions',
          'sealed_file': '$scope/file',
          'sealed_time': peerMessageTimeScope(peer, id, outgoing),
          'sealed_expiry': peerMessageExpiryScope(peer, id),
        };
      },
    },
    onOpened: (table, row) {
      if (table == 'peer_index') {
        peers[row['id'] as String] = (row['sealed'] as _Open).text;
      }
      return table != 'peer_message' || !_unseenOnce(row);
    },
  );

  await writer.database(localChats, localChatsFile, {
    'conversation': (row) => {
      'sealed_title': 'local/conversation/${row['id']}/title',
    },
    'message': (row) => {
      'sealed_body': 'local/message/${row['id']}/body',
      'sealed_attachment': 'local/message/${row['id']}/attachment',
      'sealed_time': 'local/message/${row['id']}/time',
    },
  });

  await ContactBook(const PreviewProfile(), cipher: cipher).withDatabaseIn(
    folder,
    (db) => writer.database(db, contactsFile, {
      'sealed_contact': (row) => {'sealed': 'contact-v1/${row['id']}'},
    }),
  );
  return writer.unread;
}

/// Whether [row] is a message to be seen once that was not seen yet. A copy of it
/// could be seen again and again.
bool _unseenOnce(Map<String, Object?> row) {
  if (row['outgoing'] == 1 || row['deleted'] == 1) return false;
  final file = row['sealed_file'];
  if (file is! _Open) return row['one_time'] == 1;
  const gone = {'ended', 'removed', 'viewed'};
  return PeerMessageStore.isOneTimeFile(file.text) &&
      !gone.contains(row['file_state']);
}

/// An opened value and what it was bound to.
class _Open {
  const _Open(this.scope, this.text);

  factory _Open.fromJson(Map<Object?, Object?> json) => switch (json) {
    {'at': final String scope, 'text': final String text} => _Open(scope, text),
    _ => throw backupFailure,
  };

  final String scope;
  final String text;

  Map<String, Object?> toJson() => {'at': scope, 'text': text};
}

/// Names what each sealed column of a row is bound to; null leaves the row out.
typedef _Scopes = Map<String, String>? Function(Map<String, Object?> row);

class _Writer {
  _Writer(this._sink, this._cipher, this._onMessages);

  final BackupSink _sink;
  final HistoryCipher _cipher;
  final void Function(int count)? _onMessages;
  int unread = 0;
  int _messages = 0;

  static const _page = 200;
  // Opening waits for the system, not for the processor.
  static const _together = 8;

  Future<void> _json(String name, Object value) async {
    await _sink.begin(name);
    await _sink.add(utf8.encode(jsonEncode(value)));
  }

  Future<void> file(String name, File file, _SmallFile known) async {
    final Uint8List data;
    try {
      data = await file.readAsBytes();
    } on FileSystemException {
      return; // Gone meanwhile.
    }
    if (data.length > _maxSmallFile) return;
    switch (known) {
      case (kind: _sealed, :final scope?):
        await _json(
          '$_sealed$name',
          _Open(scope, await _cipher.open(scope, data)),
        );
      case (kind: _pieces, :final scope?):
        final List<_Open> pieces;
        try {
          pieces = [
            for (final (at, piece) in SealedText.pieces(scope, data))
              _Open(at, await _cipher.open(at, piece)),
          ];
        } catch (_) {
          return; // The application does without it, too.
        }
        await _json('$_pieces$name', pieces);
      default:
        await _sink.begin('$_plain$name');
        if (data.isNotEmpty) await _sink.add(data);
    }
  }

  /// Writes the layout of [db], then its rows: first those of the tables in
  /// [sealed], in this order. [onOpened] sees each opened row and may leave it out.
  Future<void> database(
    Database db,
    String name,
    Map<String, _Scopes> sealed, {
    bool Function(String table, Map<String, Object?> row)? onOpened,
  }) async {
    final layout = await db.rawQuery(
      "SELECT type, name, sql FROM sqlite_master WHERE sql IS NOT NULL "
      "AND name NOT LIKE 'sqlite_%' ORDER BY type DESC, name",
    );
    await _sink.begin('$_rows$name');
    final lines = _Lines(_sink);
    await lines.add({
      'version': await db.getVersion(),
      'layout': [for (final item in layout) item['sql']],
    });
    final tables = {
      ...sealed.keys,
      for (final item in layout)
        if (item['type'] == 'table') item['name'] as String,
    };
    for (final table in tables) {
      final scopes = sealed[table] ?? (_) => const <String, String>{};
      final messages = table == 'peer_message' || table == 'message';
      for (var last = 0; ;) {
        final rows = await db.rawQuery(
          'SELECT rowid AS "row id", * FROM "$table" WHERE rowid > ? '
          'ORDER BY rowid LIMIT $_page',
          [last],
        );
        if (rows.isEmpty) break;
        last = rows.last['row id'] as int;
        for (var i = 0; i < rows.length; i += _together) {
          final opened = await Future.wait([
            for (final row in rows.skip(i).take(_together))
              _open(row, scopes, mayFail: messages),
          ]);
          for (final row in opened) {
            if (row == null || !(onOpened?.call(table, row) ?? true)) continue;
            await lines.add({'table': table, 'row': row});
            if (messages) _messages++;
          }
        }
        if (messages) _onMessages?.call(_messages);
        if (rows.length < _page) break;
      }
    }
    await lines.flush();
  }

  Future<Map<String, Object?>?> _open(
    Map<String, Object?> row,
    _Scopes scopes, {
    required bool mayFail,
  }) async {
    final bound = scopes(row);
    if (bound == null) return null;
    try {
      return {
        for (final MapEntry(key: column, :value) in row.entries)
          if (column != 'row id')
            column: switch ((value, bound[column])) {
              // Nothing is left of a deleted message.
              (final Uint8List data, final scope?) when data.isNotEmpty =>
                _Open(scope, await _cipher.open(scope, data)),
              (final Uint8List data, _) => {'bytes': base64Encode(data)},
              _ => value,
            },
      };
    } catch (_) {
      if (!mayFail) rethrow;
      unread++;
      return null;
    }
  }
}

/// Collects lines into larger parts.
class _Lines {
  _Lines(this._sink);

  final BackupSink _sink;
  final _waiting = BytesBuilder();

  Future<void> add(Object value) async {
    _waiting
      ..add(utf8.encode(jsonEncode(value)))
      ..addByte(0x0a);
    if (_waiting.length > 1 << 18) await flush();
  }

  Future<void> flush() async {
    if (_waiting.isNotEmpty) await _sink.add(_waiting.takeBytes());
  }
}

/// Writes the profile of [owner] from [source] to [folder], which holds none, and
/// seals it for this device. If it fails, [folder] holds a part of a profile.
Future<void> readProfile(
  Directory folder,
  BackupSource source, {
  required String owner,
  HistoryCipher cipher = const HistoryCipher(),
  void Function(int count)? onMessages,
}) async {
  final done = <String>{};
  // One that has the key first: the others may then be sealed side by side.
  await cipher.seal('backup', '1', create: true);
  for (
    var entry = await source.next();
    entry != null;
    entry = await source.next()
  ) {
    if (entry.startsWith(enginePrefix)) {
      await source.keep(entry);
      continue;
    }
    if (!done.add(entry)) throw backupFailure;
    if (entry.startsWith(_rows)) {
      await _readDatabase(
        folder,
        entry.substring(_rows.length),
        source,
        cipher,
        onMessages,
      );
      continue;
    }
    final end = entry.indexOf('/') + 1;
    final name = entry.substring(end);
    final known = _smallFile(name, owner);
    // One of a later version may be unknown here.
    if (known == null || known.kind != entry.substring(0, end)) continue;
    final data = await _readAll(source);
    final List<int> kept;
    switch (known.kind) {
      case _sealed:
        kept = await _seal(cipher, _Open.fromJson(_decode(data) as Map));
      case _pieces:
        kept = SealedText.join([
          for (final piece in _decode(data) as List)
            await _seal(cipher, _Open.fromJson(piece as Map)),
        ]);
      default:
        kept = data;
    }
    final file = File(path.joinAll([folder.path, ...name.split('/')]));
    await file.parent.create(recursive: true);
    await file.writeAsBytes(kept, flush: true);
  }
  // The rest is of no use without them.
  for (final name in backupLayouts.keys) {
    if (!done.contains('$_rows$name')) throw backupFailure;
  }
}

Future<Uint8List> _seal(HistoryCipher cipher, _Open value) =>
    cipher.seal(value.scope, value.text, create: true);

Object? _decode(List<int> data) {
  try {
    return jsonDecode(utf8.decode(data));
  } on FormatException {
    throw backupFailure;
  }
}

Future<Uint8List> _readAll(BackupSource source) async {
  final data = BytesBuilder();
  for (
    var part = await source.read();
    part != null;
    part = await source.read()
  ) {
    data.add(part);
    if (data.length > 2 * _maxSmallFile) throw backupFailure;
  }
  return data.takeBytes();
}

Stream<Map<String, Object?>> _readLines(BackupSource source) async* {
  var rest = BytesBuilder();
  for (
    var part = await source.read();
    part != null;
    part = await source.read()
  ) {
    var start = 0;
    for (
      var end = part.indexOf(0x0a);
      end >= 0;
      end = part.indexOf(0x0a, start)
    ) {
      rest.add(Uint8List.sublistView(part, start, end));
      yield (_decode(rest.takeBytes()) as Map).cast<String, Object?>();
      start = end + 1;
    }
    rest.add(Uint8List.sublistView(part, start));
    if (rest.length > _maxLine) throw backupFailure;
  }
  if (rest.isNotEmpty) throw backupFailure;
}

final _layout = RegExp(r'^CREATE (TABLE|INDEX|UNIQUE INDEX) ');
final _word = RegExp(r'^\w+$');

/// Makes a database of the layout it had. An earlier one is brought up to date
/// when the application opens it, as after an update.
Future<void> _readDatabase(
  Directory folder,
  String name,
  BackupSource source,
  HistoryCipher cipher,
  void Function(int count)? onMessages,
) async {
  final newest = backupLayouts[name];
  if (newest == null) return; // Of a later version.
  final db = await openProfileDatabase(
    path.join(folder.path, name),
    cipher,
    options: OpenDatabaseOptions(singleInstance: false),
  );
  try {
    int? version;
    var messages = 0;
    final waiting = <(String, Map<String, Object?>)>[];
    Future<void> flush() async {
      final batch = db.batch();
      for (var i = 0; i < waiting.length; i += _Writer._together) {
        final sealed = await Future.wait([
          for (final (_, row) in waiting.skip(i).take(_Writer._together))
            _sealRow(cipher, row),
        ]);
        for (final (at, row) in sealed.indexed) {
          batch.insert(waiting[i + at].$1, row);
        }
      }
      await batch.commit(noResult: true);
      waiting.clear();
      if (messages > 0) onMessages?.call(messages);
    }

    await for (final line in _readLines(source)) {
      if (version == null) {
        final layout = line['layout'];
        version = line['version'] as int?;
        if (version == null ||
            version < 1 ||
            version > newest ||
            layout is! List) {
          throw backupFailure;
        }
        for (final sql in layout.cast<String>()) {
          if (!_layout.hasMatch(sql)) throw backupFailure;
          await db.execute(sql);
        }
        continue;
      }
      final table = line['table'], row = line['row'];
      if (table is! String ||
          row is! Map<String, Object?> ||
          ![table, ...row.keys].every(_word.hasMatch)) {
        throw backupFailure;
      }
      if (table == 'peer_message' || table == 'message') messages++;
      waiting.add((table, row));
      if (waiting.length == _Writer._page) await flush();
    }
    if (version == null) throw backupFailure;
    await flush();
    await db.setVersion(version);
  } finally {
    await db.close();
  }
}

Future<Map<String, Object?>> _sealRow(
  HistoryCipher cipher,
  Map<String, Object?> row,
) async => {
  for (final MapEntry(key: column, :value) in row.entries)
    column: switch (value) {
      {'bytes': final String data} => base64Decode(data),
      final Map<String, Object?> open => await _seal(
        cipher,
        _Open.fromJson(open),
      ),
      _ => value,
    },
};
