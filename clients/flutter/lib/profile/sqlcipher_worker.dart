// sqflite_common_ffi 2.4.7 has no public pre-open key callback. Keep its
// version-pinned adapter here, in a dedicated database isolate.
// ignore_for_file: implementation_imports
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:sqflite_common_ffi/src/isolate.dart';
import 'package:sqflite_common_ffi/src/sqflite_ffi_impl.dart';
import 'package:sqflite_common_ffi/src/sqflite_import.dart';
import 'package:sqlite3/sqlite3.dart' as sql;

@Native<Int32 Function(Pointer<Void>, Pointer<Uint8>, Int32)>(
  symbol: 'sqlite3_key',
  assetId: 'package:sqlite3/src/ffi/libsqlite3.g.dart',
)
external int _key(Pointer<Void> handle, Pointer<Uint8> data, int length);

final _worker = createIsolate(_initialize);
void _initialize() {
  sqfliteFfiHandler = _EncryptedHandler(sqfliteFfiHandler);
}

Future<Database> openKeyedDatabase(
  String file,
  Uint8List key,
  bool migrate,
  OpenDatabaseOptions? options,
) async {
  final worker = await _worker;
  final factory = buildDatabaseFactory(
    tag: 'sqlcipher',
    invokeMethod: (method, [args]) {
      if (method == methodOpenDatabase) {
        args = <String, Object?>{
          ...(args as Map).cast<String, Object?>(),
          'singleInstance': false,
          'material': TransferableTypedData.fromList([key]),
          'migrate': migrate,
        };
      }
      return worker.handle(FfiMethodCall(method, args));
    },
  );
  return factory.openDatabase(file, options: options);
}

class _EncryptedHandler implements SqfliteFfiHandler {
  _EncryptedHandler(this._io);
  final SqfliteFfiHandler _io;

  @override
  Future<sql.Database> openPlatform(Map args) async {
    final bytes = (args['material'] as TransferableTypedData)
        .materialize()
        .asUint8List();
    final file = args['path'] as String;
    try {
      if (args['migrate'] == true) _convert(file, bytes);
      return _open(file, bytes, readOnly: args['readOnly'] == true);
    } finally {
      bytes.fillRange(0, bytes.length, 0);
    }
  }

  @override
  String getDatabasesPathPlatform() => _io.getDatabasesPathPlatform();
  @override
  Future<bool> handleDatabaseExistsPlatform(String path) =>
      _io.handleDatabaseExistsPlatform(path);
  @override
  Future<void> handleOptionsPlatform(Map args) =>
      _io.handleOptionsPlatform(args);
  @override
  Future<void> deleteDatabasePlatform(String path) =>
      _io.deleteDatabasePlatform(path);
  @override
  Future<Uint8List> readDatabaseBytesPlatform(String path) =>
      _io.readDatabaseBytesPlatform(path);
  @override
  Future<void> writeDatabaseBytesPlatform(String path, Uint8List bytes) =>
      _io.writeDatabaseBytesPlatform(path, bytes);
}

sql.Database _open(String file, Uint8List bytes, {bool readOnly = false}) {
  final db = sql.sqlite3.open(
    file,
    mode: readOnly ? sql.OpenMode.readOnly : sql.OpenMode.readWriteCreate,
  );
  try {
    // SQLCipher raw-key format. Never put key material into a SQL statement.
    final data = calloc<Uint8>(68);
    try {
      final raw = data.asTypedList(68);
      raw[0] = 120; // x
      raw[1] = raw[66] = 39; // apostrophe
      const hex = '0123456789abcdef';
      for (final (i, b) in bytes.indexed) {
        raw[2 + 2 * i] = hex.codeUnitAt(b >> 4);
        raw[3 + 2 * i] = hex.codeUnitAt(b & 15);
      }
      if (_key(db.handle.cast<Void>(), data, 67) != 0) {
        throw StateError('Database key rejected');
      }
    } finally {
      data.asTypedList(68).fillRange(0, 68, 0);
      calloc.free(data);
    }
    db.execute('PRAGMA cipher_log_level = NONE');
    if (db.select('PRAGMA cipher_version').isEmpty) {
      throw StateError('SQLCipher required');
    }
    db.execute('PRAGMA temp_store = MEMORY');
    db.select('SELECT count(*) FROM sqlite_master');
    // Even an empty database must have a keyed header after the first open.
    if (!readOnly && File(file).lengthSync() == 0) db.userVersion = 0;
    return db;
  } catch (_) {
    db.close();
    rethrow;
  }
}

// On interruption the original stays authoritative until the verified copy
// replaces it. The pending key can open the result even before its promotion.
void _convert(String file, Uint8List key) {
  final target = File('$file.converting');
  for (final suffix in ['', '-journal', '-wal', '-shm']) {
    final stale = File('${target.path}$suffix');
    if (stale.existsSync()) stale.deleteSync();
  }
  final copy = _open(target.path, key);
  late final int version;
  try {
    copy.execute("ATTACH DATABASE ? AS legacy KEY ''", [file]);
    if (copy
            .select('PRAGMA legacy.journal_mode = DELETE')
            .single
            .values
            .first !=
        'delete') {
      throw StateError('Database in use');
    }
    copy.execute('PRAGMA synchronous = FULL');
    copy.execute('BEGIN EXCLUSIVE');
    version =
        copy.select('PRAGMA legacy.user_version').single.values.first as int;
    copy.select("SELECT sqlcipher_export('main', 'legacy')");
    copy.userVersion = version;
    final missing = copy.select("""
      SELECT type, name, tbl_name FROM legacy.sqlite_master
      WHERE name NOT GLOB 'sqlite_*'
      EXCEPT SELECT type, name, tbl_name FROM main.sqlite_master
    """);
    if (missing.isNotEmpty) throw StateError('Incomplete database schema');
    for (final row in copy.select(
      "SELECT name FROM legacy.sqlite_master WHERE type='table' AND name NOT GLOB 'sqlite_*'",
    )) {
      final table = (row['name'] as String).replaceAll('"', '""');
      final same = copy
          .select(
            'SELECT (SELECT count(*) FROM main."$table") = (SELECT count(*) FROM legacy."$table")',
          )
          .single;
      if (same.values.first != 1) throw StateError('Incomplete database copy');
    }
    copy.execute('COMMIT');
  } finally {
    copy.close();
  }
  final check = _open(target.path, key, readOnly: true);
  try {
    if (check.userVersion != version ||
        check.select('PRAGMA integrity_check').single.values.first != 'ok' ||
        check.select('PRAGMA foreign_key_check').isNotEmpty ||
        check.select('PRAGMA cipher_integrity_check').isNotEmpty) {
      throw StateError('Database integrity check failed');
    }
  } finally {
    check.close();
  }
  target.renameSync(file);
}
