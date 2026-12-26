import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as path;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../peer/history_cipher.dart';
import '../peer/peer_message_store.dart';
import 'peer_invite.dart';
import 'preview_profile.dart';
import 'profile_database.dart';

typedef SavedContact = ({String fingerprint, String name});

/// A contact with the route and addresses the engine redials.
typedef ContactRecord = ({
  String fingerprint,
  String name,
  String route,
  List<String> endpoints,

  /// The one route the user allows, or empty for any.
  String only,
});

const _maxEndpoints = 16;
const _maxEndpointLength = 300;

/// The address book. Each contact is sealed as a whole: who they are, what the user
/// calls them and where they are met.
class ContactBook {
  const ContactBook(this._profile, {this.cipher = const HistoryCipher()});

  final PreviewProfile _profile;
  final HistoryCipher cipher;

  /// Of the layout.
  static const version = 4;

  /// What was opened before, by row and content: unsealing is slow.
  static final _opened = <String, ContactRecord>{};

  Future<List<SavedContact>> list() async => [
    for (final record in await records())
      (fingerprint: record.fingerprint, name: record.name),
  ];

  Future<List<ContactRecord>> records() => _withDatabase((db) async {
    final records = (await _rows(db)).values.toList();
    int order(ContactRecord a, ContactRecord b) {
      final byName = a.name.toLowerCase().compareTo(b.name.toLowerCase());
      return byName != 0 ? byName : a.fingerprint.compareTo(b.fingerprint);
    }

    return records..sort(order);
  });

  /// Saves a contact. A known contact keeps its route and addresses unless
  /// new ones are given.
  Future<void> saveRecord(
    String fingerprint,
    String name, {
    String? route,
    List<String> endpoints = const [],
  }) async {
    final label = name.trim();
    if (!isPeerFingerprint(fingerprint) || label.isEmpty || label.length > 48) {
      throw ArgumentError('Invalid contact');
    }
    await _change(
      fingerprint,
      (old) => (
        fingerprint: fingerprint,
        name: label,
        route: route ?? old?.route ?? 'direct',
        endpoints: _merge(endpoints, old?.endpoints ?? const []),
        only: old?.only ?? '',
      ),
    );
  }

  Future<void> saveOnly(String fingerprint, String only) => _change(
    fingerprint,
    (old) => old == null
        ? null
        : (
            fingerprint: fingerprint,
            name: old.name,
            route: old.route,
            endpoints: old.endpoints,
            only: only,
          ),
  );

  /// Replaces the addresses of a known contact with the engine's list.
  Future<void> saveEndpoints(
    String fingerprint,
    String route,
    List<String> endpoints,
  ) => _change(
    fingerprint,
    (old) => old == null
        ? null
        : (
            fingerprint: fingerprint,
            name: old.name,
            route: route,
            endpoints: _merge(endpoints, const []),
            only: old.only,
          ),
  );

  Future<void> _change(
    String fingerprint,
    ContactRecord? Function(ContactRecord? old) change,
  ) => _withDatabase(
    (db) => db.transaction((txn) async {
      final known = (await _rows(txn)).entries
          .where((entry) => entry.value.fingerprint == fingerprint)
          .firstOrNull;
      final record = change(known?.value);
      if (record == null) return;
      await _write(txn, known?.key ?? PeerMessageStore.newId(), record);
    }, exclusive: true),
  );

  Future<void> _write(
    DatabaseExecutor db,
    String id,
    ContactRecord record,
  ) async => db.insert('sealed_contact', {
    'id': id,
    'sealed': await cipher.seal(
      _scope(id),
      jsonEncode({
        'fingerprint': record.fingerprint,
        'name': record.name,
        'route': record.route,
        'endpoints': record.endpoints,
        'only': record.only,
      }),
      create: true,
    ),
  }, conflictAlgorithm: ConflictAlgorithm.replace);

  static String _scope(String id) => 'contact-v1/$id';

  /// All contacts by row. One that cannot be opened is an error: the engine would
  /// forget a contact that is not in the list.
  Future<Map<String, ContactRecord>> _rows(DatabaseExecutor db) async {
    final rows = <String, ContactRecord>{};
    for (final row in await db.query('sealed_contact')) {
      final id = row['id'] as String;
      final sealed = row['sealed'] as Uint8List;
      rows[id] = _opened['$id/${base64Encode(sealed)}'] ??= _decode(
        await cipher.open(_scope(id), sealed),
      );
    }
    if (_opened.length > 1000) _opened.clear();
    return rows;
  }

  static ContactRecord _decode(String text) {
    final value = jsonDecode(text) as Map;
    return (
      fingerprint: value['fingerprint'] as String,
      name: value['name'] as String,
      route: value['route'] as String,
      endpoints: _endpoints(value['endpoints']),
      only: value['only'] as String,
    );
  }

  static List<String> _merge(List<String> first, List<String> rest) => [
    ...{
      for (final endpoint in [...first, ...rest])
        if (endpoint.isNotEmpty && endpoint.length <= _maxEndpointLength)
          endpoint,
    },
  ].take(_maxEndpoints).toList();

  static List<String> _endpoints(Object? value) => [
    for (final item in value is List ? value : const <Object?>[])
      if (item is String && item.length <= _maxEndpointLength) item,
  ].take(_maxEndpoints).toList();

  Future<void> save(String fingerprint, String name) =>
      saveRecord(fingerprint, name);

  Future<void> remove(String fingerprint) => _withDatabase(
    (db) => db.transaction((txn) async {
      for (final MapEntry(key: id, value: record) in (await _rows(
        txn,
      )).entries) {
        if (record.fingerprint != fingerprint) continue;
        await txn.delete('sealed_contact', where: 'id = ?', whereArgs: [id]);
      }
    }, exclusive: true),
  );

  static Future<void> _create(DatabaseExecutor db) => db.execute('''
    CREATE TABLE sealed_contact (
      id TEXT PRIMARY KEY NOT NULL,
      sealed BLOB NOT NULL
    )
  ''');

  /// Before version 4 the contacts were not sealed.
  Future<void> _sealAll(DatabaseExecutor db) async {
    await _create(db);
    for (final row in await db.query('contact')) {
      Object? endpoints;
      try {
        endpoints = jsonDecode(row['endpoints'] as String? ?? '[]');
      } on FormatException {
        // The contact is kept without them.
      }
      await _write(db, PeerMessageStore.newId(), (
        fingerprint: row['fingerprint'] as String,
        name: row['name'] as String,
        route: row['route'] as String? ?? 'direct',
        endpoints: _endpoints(endpoints),
        only: row['only_route'] as String? ?? '',
      ));
    }
    await db.execute('DROP TABLE contact');
  }

  Future<T> _withDatabase<T>(Future<T> Function(Database) operation) async =>
      withDatabaseIn(await _profile.directory(), operation);

  /// Opens the address book in [directory], also for a backup.
  Future<T> withDatabaseIn<T>(
    Directory directory,
    Future<T> Function(Database) operation,
  ) async {
    var upgraded = false;
    final db = await openProfileDatabase(
      path.join(directory.path, 'peer_contacts.sqlite3'),
      cipher,
      options: OpenDatabaseOptions(
        singleInstance: false,
        version: version,
        onConfigure: (db) async {
          // Allow a second window using this profile to finish a short write.
          await db.rawQuery('PRAGMA busy_timeout = 3000');
          // What is removed or replaced does not stay in the file.
          await db.rawQuery('PRAGMA secure_delete = ON');
        },
        onCreate: (db, _) => _create(db),
        onUpgrade: (db, _, _) async {
          await _sealAll(db);
          upgraded = true;
        },
      ),
    );
    try {
      if (upgraded) await db.execute('VACUUM');
      return await operation(db);
    } finally {
      await db.close();
    }
  }
}
