import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as path;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:twopchat_preview/peer/history_cipher.dart';
import 'package:twopchat_preview/profile/erase_profile.dart';
import 'package:twopchat_preview/profile/preview_profile.dart';
import 'package:twopchat_preview/profile/profile_database.dart';

class _Profile extends PreviewProfile {
  const _Profile(this.folder);
  final Directory folder;

  @override
  Future<Directory> directory() async => folder;
}

// Simulate the OS wrapping service. SQLCipher itself runs unmodified.
class _Device extends HistoryCipher {
  const _Device();
  @override
  Future<Uint8List> seal(
    String scope,
    String text, {
    required bool create,
  }) async => utf8.encode(jsonEncode([scope, text]));
  @override
  Future<String> open(String scope, Uint8List cipher) async {
    final parts = jsonDecode(utf8.decode(cipher)) as List;
    if (parts.first != scope) throw StateError('Wrong database');
    return parts.last as String;
  }
}

void main() {
  const device = _Device();
  late String file;
  const marker = 'private-message-id-1234567';
  setUp(() async {
    final dir = await Directory.systemTemp.createTemp('profile-sqlcipher-');
    addTearDown(() => dir.delete(recursive: true));
    file = path.join(dir.path, 'test.sqlite3');
  });

  Future<void> seed(Database db) async {
    await db.execute('CREATE TABLE private_metadata (id TEXT PRIMARY KEY)');
    await db.insert('private_metadata', {'id': marker});
    await db.setVersion(9);
  }

  test('erasing a legacy profile needs no conversion or new keys', () async {
    final folder = await Directory(path.join(path.dirname(file), 'profile'))
        .create();
    final attachment = await File('$file.attachment').writeAsString('legacy');
    final db = await databaseFactoryFfi.openDatabase(
      path.join(folder.path, 'local_chats.sqlite3'),
    );
    await db.execute('CREATE TABLE message (attachment_path TEXT)');
    await db.insert('message', {'attachment_path': attachment.path});
    await db.close();
    await eraseProfile(_Profile(folder));
    expect(await folder.list().isEmpty, isTrue);
    expect(await attachment.exists(), isFalse);
  }, skip: Platform.isAndroid);

  test(
    'cleanup reads encrypted data without promoting a pending key',
    () async {
      final db = await openProfileDatabase(file, device);
      await seed(db);
      await db.close();
      final wrapped = File('$file.wrapped');
      final pending = await wrapped.rename('$file.pending');
      final reader = await openForAttachmentCleanup(File(file), device);
      addTearDown(reader.close);
      expect((await reader.query('private_metadata')).single['id'], marker);
      expect(await pending.exists(), isTrue);
      expect(await wrapped.exists(), isFalse);
      await expectLater(reader.delete('private_metadata'), throwsA(anything));
    },
  );

  test('simultaneous opens share the same new database key', () async {
    final handles = await Future.wait(
      List.generate(5, (_) => openProfileDatabase(file, device)),
    );
    try {
      await seed(handles.first);
      for (final db in handles.skip(1)) {
        expect((await db.query('private_metadata')).single['id'], marker);
      }
    } finally {
      for (final db in handles) {
        await db.close();
      }
    }
  });

  test('committed rows still in a legacy WAL survive migration', () async {
    final source = '$file.source';
    final old = await databaseFactoryFfi.openDatabase(source);
    try {
      await old.rawQuery('PRAGMA journal_mode=WAL');
      await old.rawQuery('PRAGMA wal_autocheckpoint=0');
      await seed(old);
      // Reproduce the files left by a stopped writer before checkpointing.
      await File(source).copy(file);
      await File('$source-wal').copy('$file-wal');
    } finally {
      await old.close();
    }
    final db = await openProfileDatabase(file, device);
    addTearDown(db.close);
    expect(await db.getVersion(), 9);
    expect((await db.query('private_metadata')).single['id'], marker);
    expect(await File('$file-wal').exists(), isFalse);
  });

  test(
    'contention leaves the original intact until the writer closes',
    () async {
      final old = await databaseFactoryFfi.openDatabase(file);
      await seed(old);
      try {
        await old.transaction((txn) async {
          await txn.insert('private_metadata', {'id': 'second'});
          await expectLater(
            openProfileDatabase(file, device),
            throwsA(anything),
          );
        });
      } finally {
        await old.close();
      }
      final db = await openProfileDatabase(file, device);
      addTearDown(db.close);
      expect(
        (await db.query('private_metadata')).map((row) => row['id']),
        unorderedEquals([marker, 'second']),
      );
    },
  );

  test(
    'schema, identifiers and WAL are protected and opening requires the key',
    () async {
      final db = await openProfileDatabase(file, device);
      try {
        expect(await db.rawQuery('PRAGMA cipher_version'), isNotEmpty);
        expect((await db.rawQuery('PRAGMA temp_store')).single.values.first, 2);
        await db.rawQuery('PRAGMA journal_mode=WAL');
        await seed(db);
        for (final suffix in ['', '-wal']) {
          final bytes = await File('$file$suffix').readAsBytes();
          expect(bytes, isNotEmpty);
          final data = latin1.decode(bytes);
          for (final value in ['SQLite format 3', marker, 'private_metadata']) {
            expect(data, isNot(contains(value)));
          }
        }
      } finally {
        await db.close();
      }
      final raw = await databaseFactoryFfi.openDatabase(file);
      try {
        await expectLater(
          raw.rawQuery('SELECT * FROM sqlite_master'),
          throwsA(anything),
        );
      } finally {
        await raw.close();
      }
      final wrapped = File('$file.wrapped');
      final original = await wrapped.readAsBytes();
      await wrapped.delete();
      await expectLater(openProfileDatabase(file, device), throwsStateError);
      expect(await wrapped.exists(), isFalse);
      await wrapped.writeAsBytes(
        await device.seal(
          'database-key-v1/test.sqlite3',
          base64Encode(Uint8List(32)),
          create: true,
        ),
      );
      await expectLater(openProfileDatabase(file, device), throwsA(anything));
      await wrapped.writeAsBytes(original);
      final reopened = await openProfileDatabase(file, device);
      addTearDown(reopened.close);
      expect((await reopened.query('private_metadata')).single['id'], marker);
    },
  );

  test(
    'legacy WAL database migrates, interrupted key promotion resumes',
    () async {
      final old = await databaseFactoryFfi.openDatabase(file);
      await old.rawQuery('PRAGMA journal_mode=WAL');
      await seed(old);
      await old.close();
      await File('$file.converting').writeAsString('unfinished');
      final db = await openProfileDatabase(file, device);
      expect(await db.getVersion(), 9);
      expect((await db.query('private_metadata')).single['id'], marker);
      await db.close();
      expect(
        latin1.decode(await File(file).readAsBytes()),
        isNot(contains(marker)),
      );
      await File('$file.wrapped').rename('$file.pending');
      final resumed = await openProfileDatabase(file, device);
      addTearDown(resumed.close);
      expect(await File('$file.wrapped').exists(), isTrue);
      expect((await resumed.query('private_metadata')).single['id'], marker);
    },
  );

  test(
    'failed integrity check preserves the original and permits retry',
    () async {
      final old = await databaseFactoryFfi.openDatabase(file);
      await seed(old);
      await old.execute(
        'CREATE TABLE child (ref TEXT REFERENCES private_metadata(id))',
      );
      await old.insert('child', {'ref': 'missing'});
      await old.close();
      await expectLater(openProfileDatabase(file, device), throwsA(anything));
      expect(await File('$file.pending').exists(), isTrue);
      final source = await databaseFactoryFfi.openDatabase(file);
      expect((await source.query('private_metadata')).single['id'], marker);
      await source.delete('child');
      await source.close();
      final db = await openProfileDatabase(file, device);
      addTearDown(db.close);
      expect((await db.query('private_metadata')).single['id'], marker);
    },
  );
}
