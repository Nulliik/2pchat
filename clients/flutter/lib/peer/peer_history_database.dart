import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as path;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../profile/preview_profile.dart';
import '../profile/profile_database.dart';
import 'history_cipher.dart';
import 'native_peer_api.dart';
import 'peer_message_store.dart';

const _fileName = 'peer_history.sqlite3';

const profileOwnerScope = 'profile-owner-v1';
String peerIndexScope(String id) => 'peer-index-v1/$id';
String peerMessageTimeScope(String peer, String id, bool outgoing) =>
    'peer-time-v1/$peer/$id/${outgoing ? 'out' : 'in'}';
String peerMessageExpiryScope(String peer, String id) =>
    'peer-expiry-v1/$peer/$id';

class PeerHistoryDatabase {
  PeerHistoryDatabase._(this.database, this._lease, this._lockPath);

  /// Of the layout.
  static const version = 9;

  static final _opened = <String>{};
  final Database database;
  final RandomAccessFile _lease;
  final String _lockPath;

  static Future<PeerHistoryDatabase> open(
    PreviewProfile profile, {
    HistoryCipher cipher = const HistoryCipher(),
  }) async {
    final folder = (await profile.directory()).path;
    final lockPath = path.join(folder, 'peer_history.lock');
    if (!_opened.add(lockPath)) throw const PeerFailure('historyBusy');
    RandomAccessFile? lease;
    var upgraded = false;
    try {
      lease = await File(lockPath).open(mode: FileMode.append);
      try {
        await lease.lock(FileLock.exclusive);
      } on FileSystemException {
        throw const PeerFailure('historyBusy');
      }
      final db = await openProfileDatabase(
        path.join(folder, _fileName),
        cipher,
        options: OpenDatabaseOptions(
          version: version,
          singleInstance: false,
          onConfigure: (db) async {
            await db.execute('PRAGMA synchronous = FULL');
            // What is erased or replaced does not stay in the file.
            await db.rawQuery('PRAGMA secure_delete = ON');
          },
          onCreate: (db, _) async {
            await db.execute('''
              CREATE TABLE profile_identity (
                singleton INTEGER PRIMARY KEY CHECK (singleton = 1),
                fingerprint TEXT NOT NULL
              )
            ''');
            await db.execute('''
              CREATE TABLE peer_message (
                sequence INTEGER PRIMARY KEY,
                peer TEXT NOT NULL,
                message_id TEXT NOT NULL,
                outgoing INTEGER NOT NULL CHECK (outgoing IN (0, 1)),
                delivered INTEGER NOT NULL CHECK (delivered IN (0, 1) AND delivered <= outgoing),
                time_ms INTEGER NOT NULL,
                encrypted_body BLOB NOT NULL,
                UNIQUE (peer, outgoing, message_id)
              )
            ''');
            await db.execute('''
              CREATE INDEX peer_history ON peer_message(peer, sequence DESC)
            ''');
            await db.execute('''
              CREATE INDEX peer_pending ON peer_message(peer, sequence)
              WHERE outgoing = 1 AND delivered = 0
            ''');
            await _upgradeToV2(db);
            await _upgradeToV3(db);
            await _upgradeToV4(db);
            await _upgradeToV5(db);
            await _upgradeToV6(db, cipher);
            await _upgradeToV7(db);
            await _upgradeToV8(db, cipher);
            await _upgradeToV9(db, cipher);
          },
          onUpgrade: (db, from, _) async {
            if (from < 2) await _upgradeToV2(db);
            if (from < 3) await _upgradeToV3(db);
            if (from < 4) await _upgradeToV4(db);
            if (from < 5) await _upgradeToV5(db);
            if (from < 6) {
              await _upgradeToV6(db, cipher);
              upgraded = true;
            }
            if (from < 7) await _upgradeToV7(db);
            if (from < 8) {
              await _upgradeToV8(db, cipher);
              upgraded = true;
            }
            if (from < 9) {
              await _upgradeToV9(db, cipher);
              upgraded = true;
            }
          },
        ),
      );
      // Pages that earlier versions freed hold who wrote.
      if (upgraded) await db.execute('VACUUM');
      return PeerHistoryDatabase._(db, lease, lockPath);
    } catch (_) {
      try {
        await lease?.close();
      } finally {
        _opened.remove(lockPath);
      }
      rethrow;
    }
  }

  /// Version 2: read state, edits, tombstones, replies, reactions and the queue
  /// of actions to repeat until the peer applies them. Reply quotes and
  /// reactions are sealed like message bodies.
  static Future<void> _upgradeToV2(DatabaseExecutor db) async {
    for (final column in [
      'is_read INTEGER NOT NULL DEFAULT 0',
      'edited INTEGER NOT NULL DEFAULT 0',
      'deleted INTEGER NOT NULL DEFAULT 0',
      'sealed_reply BLOB',
      'sealed_reactions BLOB',
    ]) {
      await db.execute('ALTER TABLE peer_message ADD COLUMN $column');
    }
    // Messages from before the read state existed are not new.
    await db.execute('UPDATE peer_message SET is_read = 1 WHERE outgoing = 0');
    await db.execute('''
      CREATE TABLE peer_control (
        peer TEXT NOT NULL,
        control_id TEXT NOT NULL,
        kind TEXT NOT NULL,
        message_id TEXT NOT NULL,
        outgoing INTEGER NOT NULL,
        tries INTEGER NOT NULL DEFAULT 0,
        PRIMARY KEY (peer, control_id)
      )
    ''');
  }

  /// Version 3: files. The sealed metadata holds the key of the stored file.
  static Future<void> _upgradeToV3(DatabaseExecutor db) async {
    await db.execute('ALTER TABLE peer_message ADD COLUMN sealed_file BLOB');
    await db.execute('ALTER TABLE peer_message ADD COLUMN file_state TEXT');
  }

  /// Version 4: the pinned message of each conversation. Both sides may pin;
  /// the higher version wins, then the greater fingerprint.
  static Future<void> _upgradeToV4(DatabaseExecutor db) => db.execute('''
    CREATE TABLE peer_pin (
      peer TEXT PRIMARY KEY NOT NULL,
      message_id TEXT,
      outgoing INTEGER NOT NULL DEFAULT 0,
      version INTEGER NOT NULL,
      actor TEXT NOT NULL
    )
  ''');

  /// Version 5: notices, such as a changed wallpaper, between the messages.
  static Future<void> _upgradeToV5(DatabaseExecutor db) => db.execute(
    'ALTER TABLE peer_message ADD COLUMN notice INTEGER NOT NULL DEFAULT 0',
  );

  /// Version 6: the rows name peers by random IDs, and who they are is sealed, as
  /// is the owner.
  static Future<void> _upgradeToV6(
    DatabaseExecutor db,
    HistoryCipher cipher,
  ) async {
    await db.execute('''
      CREATE TABLE peer_index (
        id TEXT PRIMARY KEY NOT NULL,
        sealed BLOB NOT NULL
      )
    ''');
    await db.execute('''
      CREATE TABLE profile_owner (
        singleton INTEGER PRIMARY KEY CHECK (singleton = 1),
        sealed BLOB NOT NULL
      )
    ''');
    final create = (await db.query(
      'peer_message',
      columns: ['sequence'],
      limit: 1,
    )).isEmpty;
    for (final row in await db.query('profile_identity')) {
      await db.insert('profile_owner', {
        'singleton': 1,
        'sealed': await cipher.seal(
          profileOwnerScope,
          row['fingerprint'] as String,
          create: create,
        ),
      });
    }
    await db.execute('DROP TABLE profile_identity');
    await db.execute(
      "UPDATE peer_pin SET actor = CASE actor WHEN peer THEN 'peer' ELSE 'me' END",
    );
    const tables = ['peer_message', 'peer_control', 'peer_pin'];
    final peers = {
      for (final table in tables)
        for (final row in await db.query(
          table,
          distinct: true,
          columns: ['peer'],
        ))
          row['peer'] as String,
    };
    for (final peer in peers) {
      final id = PeerMessageStore.newId();
      await db.insert('peer_index', {
        'id': id,
        'sealed': await cipher.seal(peerIndexScope(id), peer, create: create),
      });
      for (final table in tables) {
        await db.update(
          table,
          {'peer': id},
          where: 'peer = ?',
          whereArgs: [peer],
        );
      }
    }
  }

  /// Version 7: one-time text state and its locally persisted expiry deadline.
  static Future<void> _upgradeToV7(DatabaseExecutor db) async {
    await db.execute(
      'ALTER TABLE peer_message ADD COLUMN one_time INTEGER NOT NULL DEFAULT 0',
    );
    await db.execute(
      'ALTER TABLE peer_message ADD COLUMN expires_at_ms INTEGER',
    );
  }

  /// Version 8: message timestamps are sealed; the zero keeps the old column
  /// usable by older queries during migration and never represents an actual time.
  static Future<void> _upgradeToV8(
    DatabaseExecutor db,
    HistoryCipher cipher,
  ) async {
    await db.execute('ALTER TABLE peer_message ADD COLUMN sealed_time BLOB');
    final peers = <String, String>{};
    for (final row in await db.query('peer_index')) {
      final id = row['id'] as String;
      peers[id] = await cipher.open(
        peerIndexScope(id),
        row['sealed'] as Uint8List,
      );
    }
    final rows = await db.query(
      'peer_message',
      columns: ['sequence', 'peer', 'message_id', 'outgoing', 'time_ms'],
    );
    for (var i = 0; i < rows.length; i++) {
      final row = rows[i];
      final peer = peers[row['peer']] ?? (throw const PeerFailure('history'));
      final id = row['message_id'] as String;
      final outgoing = row['outgoing'] == 1;
      await db.update(
        'peer_message',
        {
          'time_ms': 0,
          'sealed_time': await cipher.seal(
            peerMessageTimeScope(peer, id, outgoing),
            (row['time_ms'] as int).toString(),
            create: i == 0,
          ),
        },
        where: 'sequence = ?',
        whereArgs: [row['sequence']],
      );
    }
  }

  /// Version 9: one-time message deadlines are sealed against peer and message.
  static Future<void> _upgradeToV9(
    DatabaseExecutor db,
    HistoryCipher cipher,
  ) async {
    await db.execute('ALTER TABLE peer_message ADD COLUMN sealed_expiry BLOB');
    final peers = <String, String>{};
    for (final row in await db.query('peer_index')) {
      final id = row['id'] as String;
      peers[id] = await cipher.open(
        peerIndexScope(id),
        row['sealed'] as Uint8List,
      );
    }
    final rows = await db.query(
      'peer_message',
      columns: ['sequence', 'peer', 'message_id', 'expires_at_ms'],
    );
    for (var i = 0; i < rows.length; i++) {
      final row = rows[i];
      final expiry = row['expires_at_ms'] as int?;
      final peer = peers[row['peer']];
      final id = row['message_id'] as String;
      if (expiry != null && peer == null) {
        throw const PeerFailure('history');
      }
      await db.update(
        'peer_message',
        {
          'expires_at_ms': 0,
          'sealed_expiry': expiry == null
              ? null
              : await cipher.seal(
                  peerMessageExpiryScope(peer!, id),
                  expiry.toString(),
                  create: false,
                ),
        },
        where: 'sequence = ?',
        whereArgs: [row['sequence']],
      );
    }
  }

  Future<void> close() async {
    try {
      await database.close();
    } finally {
      try {
        await _lease.close();
      } finally {
        _opened.remove(_lockPath);
      }
    }
  }
}
