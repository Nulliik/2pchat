import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path/path.dart' as path;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:twopchat_preview/lock/app_lock.dart';
import 'package:twopchat_preview/peer/history_cipher.dart';
import 'package:twopchat_preview/profile/preview_profile.dart';
import 'package:twopchat_preview/profile/profile_database.dart';

class _Profile extends PreviewProfile {
  const _Profile(this.folder);
  final Directory folder;

  @override
  Future<Directory> directory() async => folder;
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('a locked profile retains history and signals the erase code', (
    _,
  ) async {
    final folder = await Directory.systemTemp.createTemp('cipher-lock-');
    addTearDown(() => folder.delete(recursive: true));
    final lock = AppLock(_Profile(folder));
    addTearDown(lock.dispose);
    await lock.load();
    await lock.setCode('1234');
    expect(await lock.setEraseCode('4567'), isTrue);
    final file = path.join(folder.path, 'peer_history.sqlite3');
    final db = await openProfileDatabase(file, const HistoryCipher());
    addTearDown(db.close);
    await db.execute('CREATE TABLE inbox (id INTEGER PRIMARY KEY)');
    lock.lock();
    expect(lock.closed, isTrue);
    await db.insert('inbox', {'id': 42});
    expect(await lock.unlock('1234'), UnlockResult.opened);
    expect((await db.query('inbox')).single['id'], 42);
    lock.lock();
    // Never call Android clearApplicationUserData in an integration test.
    var signalled = false;
    lock.onErase = () async {
      signalled = true;
    };
    expect(await lock.unlock('4567'), UnlockResult.erase);
    expect(signalled, isTrue);
  });

  testWidgets(
    'device protection wraps SQLCipher keys across migration and reopen',
    (_) async {
      final folder = await Directory.systemTemp.createTemp('cipher-device-');
      addTearDown(() => folder.delete(recursive: true));
      final file = path.join(folder.path, 'local_chats.sqlite3');
      const cipher = HistoryCipher();
      final old = await databaseFactoryFfi.openDatabase(file);
      await old.execute(
        'CREATE TABLE private_metadata (id INTEGER PRIMARY KEY, label TEXT)',
      );
      await old.execute(
        "WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i+1 FROM n WHERE i<10000) INSERT INTO private_metadata SELECT i, 'test-record-' || i FROM n",
      );
      await old.setVersion(5);
      await old.close();

      final clock = Stopwatch()..start();
      final db = await openProfileDatabase(file, cipher);
      final migration = clock.elapsedMilliseconds;
      expect(await db.getVersion(), 5);
      expect(
        (await db.rawQuery('SELECT count(*) FROM private_metadata'))
            .single
            .values
            .first,
        10000,
      );
      await db.close();
      final bytes = latin1.decode(await File(file).readAsBytes());
      expect(bytes, isNot(contains('SQLite format 3')));
      expect(bytes, isNot(contains('private_metadata')));
      expect(bytes, isNot(contains('test-record-')));

      clock.reset();
      final again = await openProfileDatabase(file, cipher);
      addTearDown(again.close);
      final reopen = clock.elapsedMilliseconds;
      clock.reset();
      final rows = await again.query(
        'private_metadata',
        orderBy: 'id DESC',
        limit: 40,
      );
      expect(rows.first['label'], 'test-record-10000');
      IntegrationTestWidgetsFlutterBinding.instance.reportData = {
        'migrationMs': migration,
        'reopenMs': reopen,
        'pageMs': clock.elapsedMilliseconds,
      };
      debugPrint(
        "Synthetic storage timings: ${IntegrationTestWidgetsFlutterBinding.instance.reportData}",
      );
    },
  );
}
