import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as path;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:twopchat_preview/peer/history_cipher.dart';
import 'package:twopchat_preview/peer/peer_message_store.dart';
import 'package:twopchat_preview/profile/preview_profile.dart';
import 'package:twopchat_preview/profile/profile_database.dart';

void main() {
  late PeerMessageStore store;
  late Directory directory;
  var storeClosed = false;
  final peer = base64Encode(List.filled(32, 2));

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('2pchat-unread-');
    addTearDown(() => directory.delete(recursive: true));
    store = await PeerMessageStore.open(
      _TestProfile(directory),
      cipher: const _PlainCipher(),
    );
    storeClosed = false;
    addTearDown(() async {
      if (!storeClosed) await store.close();
    });
    await store.bindIdentity(base64Encode(List.filled(32, 1)));
  });

  Future<int> unread() async => (await store.threads()).single.unread;

  test('a sealed one-time message is not unread once it was seen', () async {
    await store.receive(peer, 'once', 'private', oneTime: true);
    expect(await unread(), 1);

    expect(await store.readAll(peer), isTrue);
    expect(await unread(), 0);
    expect(await store.readAll(peer), isFalse);
    // The author hears of it only when it is opened.
    expect(await store.controls(peer), isEmpty);
    expect((await store.message(peer, 'once', outgoing: false))!.read, isFalse);

    await store.openOneTimeText(peer, 'once');
    expect(await store.controls(peer), hasLength(1));
    expect((await store.message(peer, 'once', outgoing: false))!.read, isTrue);
  });

  test('a later message counts alone after the chat was seen', () async {
    await store.receive(peer, 'once', 'private', oneTime: true);
    await store.receive(peer, 'first', 'hello');
    await store.readAll(peer);
    expect(await store.controls(peer), hasLength(1));
    await store.receive(peer, 'second', 'again');
    expect(await unread(), 1);
  });

  test('thread activity time is restored from its sealed row value', () async {
    final message = await store.receive(peer, 'timed', 'hello');
    expect(
      (await store.threads()).single.time.millisecondsSinceEpoch,
      message!.time.millisecondsSinceEpoch,
    );

    await store.close();
    storeClosed = true;
    sqfliteFfiInit();
    final database = await openProfileDatabase(
      path.join(directory.path, 'peer_history.sqlite3'),
      const _PlainCipher(),
    );
    final row = (await database.query('peer_message')).single;
    expect(row['time_ms'], 0);
    expect(
      utf8.decode(row['sealed_time'] as Uint8List),
      message.time.millisecondsSinceEpoch.toString(),
    );
    await database.update(
      'peer_message',
      {'time_ms': message.time.millisecondsSinceEpoch},
      where: 'sequence = ?',
      whereArgs: [row['sequence']],
    );
    await database.execute('ALTER TABLE peer_message DROP COLUMN sealed_time');
    await database.execute(
      'ALTER TABLE peer_message DROP COLUMN sealed_expiry',
    );
    await database.setVersion(7);
    await database.close();

    store = await PeerMessageStore.open(
      _TestProfile(directory),
      cipher: const _PlainCipher(),
    );
    storeClosed = false;
    expect(
      (await store.threads()).single.time.millisecondsSinceEpoch,
      message.time.millisecondsSinceEpoch,
    );
    await store.close();
    storeClosed = true;

    final migrated = await openProfileDatabase(
      path.join(directory.path, 'peer_history.sqlite3'),
      const _PlainCipher(),
    );
    final migratedRow = (await migrated.query('peer_message')).single;
    expect(migratedRow['time_ms'], 0);
    expect(migratedRow['sealed_time'], isNotNull);
    await migrated.close();
  });

  test(
    'one-time deadlines are sealed and survive migration from version 8',
    () async {
      await store.receive(peer, 'one-time-deadline', 'private', oneTime: true);
      final deadline = (await store.openOneTimeText(
        peer,
        'one-time-deadline',
      ))!;
      final deadlineMs = deadline.millisecondsSinceEpoch;

      await store.close();
      storeClosed = true;
      sqfliteFfiInit();
      final database = await openProfileDatabase(
        path.join(directory.path, 'peer_history.sqlite3'),
        const _PlainCipher(),
      );
      var row = (await database.query('peer_message')).single;
      expect(row['expires_at_ms'], 0);
      expect(
        utf8.decode(row['sealed_expiry'] as Uint8List),
        deadlineMs.toString(),
      );

      await database.update(
        'peer_message',
        {'expires_at_ms': deadlineMs},
        where: 'sequence = ?',
        whereArgs: [row['sequence']],
      );
      await database.execute(
        'ALTER TABLE peer_message DROP COLUMN sealed_expiry',
      );
      await database.setVersion(8);
      await database.close();

      store = await PeerMessageStore.open(
        _TestProfile(directory),
        cipher: const _PlainCipher(),
      );
      storeClosed = false;
      expect(
        (await store.oneTimeTextDeadline(
          peer,
          'one-time-deadline',
        ))?.millisecondsSinceEpoch,
        deadlineMs,
      );
      expect(
        (await store.expiringTexts()).single.expiresAt.millisecondsSinceEpoch,
        deadlineMs,
      );
      expect(await store.unopenedTexts(), isEmpty);

      await store.close();
      storeClosed = true;
      final migrated = await openProfileDatabase(
        path.join(directory.path, 'peer_history.sqlite3'),
        const _PlainCipher(),
      );
      row = (await migrated.query('peer_message')).single;
      expect(row['expires_at_ms'], 0);
      expect(
        utf8.decode(row['sealed_expiry'] as Uint8List),
        deadlineMs.toString(),
      );
      await migrated.close();
    },
  );
}

class _PlainCipher extends HistoryCipher {
  const _PlainCipher();

  @override
  Future<Uint8List> seal(
    String scope,
    String text, {
    required bool create,
  }) async => utf8.encode(text);

  @override
  Future<String> open(String scope, Uint8List cipher) async =>
      utf8.decode(cipher);
}

class _TestProfile extends PreviewProfile {
  const _TestProfile(this.folder);

  final Directory folder;

  @override
  Future<Directory> directory() async => folder;
}
