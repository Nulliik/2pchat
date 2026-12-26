import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:path/path.dart' as path;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:synchronized/synchronized.dart';

import '../peer/history_cipher.dart';
import 'sqlcipher_worker.dart';

// File locks coordinate processes. Within the Dart isolate, serialize the
// short key setup and the one-time conversion before SQLite takes over.
final _opening = Lock();

Future<Database> openProfileDatabase(
  String filename,
  HistoryCipher cipher, {
  OpenDatabaseOptions? options,
}) => _opening.synchronized(() async {
  final file = File(filename).absolute;
  final name = file.path;
  final lease = await File('$name.open-lock').open(mode: FileMode.append);
  try {
    await lease.lock(FileLock.exclusive);
    final wrapped = File('$name.wrapped');
    final pending = File('$name.pending');
    final scope = 'database-key-v1/${path.basename(name)}';
    final ready = await wrapped.exists();
    final exists = await file.exists();
    final empty = !exists || await file.length() == 0;
    final legacy = !ready && !empty && await _isSQLite(file);
    if (ready && empty) throw StateError('Expected encrypted database');
    if (!ready && !await pending.exists()) {
      if (!empty && !legacy) throw StateError('Missing database key');
      final random = Random.secure();
      final bytes = Uint8List(32);
      for (var i = 0; i < bytes.length; i++) {
        bytes[i] = random.nextInt(256);
      }
      try {
        final sealed = await cipher.seal(
          scope,
          base64Encode(bytes),
          create: true,
        );
        final tmp = File('$name.pending.tmp');
        await tmp.writeAsBytes(sealed, flush: true);
        await tmp.rename(pending.path);
      } finally {
        bytes.fillRange(0, bytes.length, 0);
      }
    }
    // Always unwrap from disk before replacing even one byte of a legacy DB.
    final key = await _readKey(cipher, scope, ready ? wrapped : pending);
    try {
      final db = await openKeyedDatabase(name, key, legacy, options);
      try {
        if (!ready) await pending.rename(wrapped.path);
        return db;
      } catch (_) {
        await db.close();
        rethrow;
      }
    } finally {
      key.fillRange(0, key.length, 0);
    }
  } finally {
    await lease.close();
  }
});

/// Erasure only needs to find old attachments. Never create a key, migrate
/// the database or require space for a second copy while deleting a profile.
/// The caller has already closed the profile. A wrapped key always wins.
Future<Database> openForAttachmentCleanup(
  File file,
  HistoryCipher cipher,
) async {
  final name = file.absolute.path;
  final wrapped = File('$name.wrapped');
  final options = OpenDatabaseOptions(readOnly: true, singleInstance: false);
  final ready = await wrapped.exists();
  if (!ready && await _isSQLite(file)) {
    return databaseFactoryFfi.openDatabase(name, options: options);
  }
  final key = await _readKey(
    cipher,
    'database-key-v1/${path.basename(name)}',
    ready ? wrapped : File('$name.pending'),
  );
  try {
    return await openKeyedDatabase(name, key, false, options);
  } finally {
    key.fillRange(0, key.length, 0);
  }
}

Future<Uint8List> _readKey(
  HistoryCipher cipher,
  String scope,
  File file,
) async {
  final key = base64Decode(await cipher.open(scope, await file.readAsBytes()));
  if (key.length != 32) {
    key.fillRange(0, key.length, 0);
    throw StateError('Invalid database key');
  }
  return key;
}

Future<bool> _isSQLite(File file) async {
  final reader = await file.open();
  try {
    return latin1.decode(await reader.read(16)) == 'SQLite format 3\x00';
  } finally {
    await reader.close();
  }
}
