import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path/path.dart' as path;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:twopchat_preview/peer/history_cipher.dart';
import 'package:twopchat_preview/peer/native_peer_api.dart';
import 'package:twopchat_preview/peer/peer_history_database.dart';
import 'package:twopchat_preview/peer/peer_message_store.dart';
import 'package:twopchat_preview/profile/preview_profile.dart';
import 'package:twopchat_preview/profile/profile_database.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('one-time text keeps its first-open deadline and queues expiry', (
    _,
  ) async {
    final directory = await Directory.systemTemp.createTemp('2pchat-once-');
    addTearDown(() => directory.delete(recursive: true));
    final peer = base64Encode(List.filled(32, 2));
    var store = await PeerMessageStore.open(_TestProfile(directory));
    addTearDown(() => store.close());
    await store.bindIdentity(base64Encode(List.filled(32, 1)));
    const id = 'once';
    await store.receive(peer, id, 'private', oneTime: true);
    final deadline = (await store.openOneTimeText(peer, id))!;
    expect(await store.openOneTimeText(peer, id), deadline);
    expect((await store.controls(peer)).map((control) => control.kind), [
      'read',
    ]);

    await store.close();
    final raw = await openProfileDatabase(
      path.join(directory.path, 'peer_history.sqlite3'),
      const HistoryCipher(),
    );
    final row = (await raw.query('peer_message'))
        .firstWhere((row) => row['message_id'] == id);
    expect(row['expires_at_ms'], 0);
    expect(row['sealed_expiry'], isA<Uint8List>());
    await raw.close();
    store = await PeerMessageStore.open(_TestProfile(directory));
    expect(await store.openOneTimeText(peer, id), deadline);
    expect((await store.expiringTexts()).single.expiresAt, deadline);

    final sent = await store.enqueue(peer, 'sent privately', oneTime: true);
    expect(await store.peerReadOneTimeText(peer, sent.id), isTrue);
    final sentTombstone = (await store.page(peer)).messages
        .firstWhere((message) => message.id == sent.id);
    expect(sentTombstone.text, isEmpty);
    expect(sentTombstone.read, isTrue);
    expect(sentTombstone.delivered, isTrue);

    expect(await store.expireOneTimeText(peer, id, deadline), isFalse);
    expect(await store.expireOneTimeText(peer, id, DateTime.now()), isTrue);
    final tombstone = (await store.page(peer)).messages
        .firstWhere((message) => message.id == id);
    expect(tombstone.oneTime, isTrue);
    expect(tombstone.text, isEmpty);
    expect((await store.controls(peer)).map((control) => control.kind), [
      'read',
      'expire',
    ]);
    expect(await store.receive(peer, id, 'private', oneTime: true), isNull);
  });

  testWidgets('commits encrypted messages and preserves receipt state', (
    _,
  ) async {
    final directory = await Directory.systemTemp.createTemp('2pchat-history-');
    addTearDown(() => directory.delete(recursive: true));
    final profile = _TestProfile(directory);
    final owner = base64Encode(List.filled(32, 1));
    final peer = base64Encode(List.filled(32, 2));
    const outgoingText = 'Queued until a real receipt';
    const incomingText = 'Stored before acknowledgement';
    final id = 'c' * 32;

    final first = await PeerMessageStore.open(profile);
    try {
      await first.bindIdentity(owner);
      final queued = await first.enqueue(peer, outgoingText);
      expect((await first.pending(peer)).single.id, queued.id);
      await expectLater(
        PeerMessageStore.open(profile),
        throwsA(isA<PeerFailure>()),
      );
      expect(await first.receive(peer, id, incomingText), isNotNull);
      expect(await first.receive(peer, id, incomingText), isNull);
      await expectLater(
        first.receive(peer, id, 'different body'),
        throwsA(isA<PeerFailure>()),
      );
    } finally {
      await first.close();
    }

    final reopened = await PeerMessageStore.open(profile);
    try {
      final page = await reopened.page(peer);
      expect(page.messages.map((message) => message.text), [
        incomingText,
        outgoingText,
      ]);
      final pending = (await reopened.pending(peer)).single;
      expect(await reopened.markDelivered(owner, pending.id), isFalse);
      expect(await reopened.markDelivered(peer, pending.id), isTrue);
      expect(await reopened.pending(peer), isEmpty);
      await expectLater(
        reopened.bindIdentity(peer),
        throwsA(isA<PeerFailure>()),
      );
      final bytes = await File(
        path.join(directory.path, 'peer_history.sqlite3'),
      ).readAsBytes();
      final readable = latin1.decode(bytes);
      expect(
        readable.contains(incomingText) || readable.contains(outgoingText),
        isFalse,
      );
    } finally {
      await reopened.close();
    }
    final raw = await openProfileDatabase(
      path.join(directory.path, 'peer_history.sqlite3'),
      const HistoryCipher(),
    );
    expect(
      (await raw.rawQuery(
        'SELECT count(*) AS count FROM peer_message WHERE time_ms != 0',
      )).single['count'],
      0,
    );
    expect(
      (await raw.rawQuery(
        'SELECT count(*) AS count FROM peer_message WHERE sealed_time IS NULL',
      )).single['count'],
      0,
    );
    await raw.close();
  });

  testWidgets('only the author changes a message and tombstones stay', (
    _,
  ) async {
    final directory = await Directory.systemTemp.createTemp('2pchat-edit-');
    addTearDown(() => directory.delete(recursive: true));
    final owner = base64Encode(List.filled(32, 5));
    final peer = base64Encode(List.filled(32, 6));
    final store = await PeerMessageStore.open(_TestProfile(directory));
    addTearDown(store.close);
    await store.bindIdentity(owner);
    final mine = await store.enqueue(
      peer,
      'my secret',
      reply: (id: 'uuid-1', text: 'quoted secret'),
    );
    const theirs = '6f1c2d3e-4b5a-6789-8abc-def012345678';
    await store.receive(peer, theirs, 'their text');
    expect((await store.threads()).single.unread, 1);

    // The peer names my message: nothing may change.
    expect(await store.edit(peer, mine.id, 'forged', outgoing: false), isFalse);
    expect(await store.delete(peer, mine.id, outgoing: false), isFalse);
    expect(await store.edit(peer, theirs, 'fixed', outgoing: false), isTrue);
    // A late copy of the first text neither conflicts nor undoes the edit.
    expect(await store.receive(peer, theirs, 'their text'), isNull);
    expect((await store.message(peer, theirs, outgoing: false))?.text, 'fixed');

    // Not delivered yet: the queued copy would overwrite the edit.
    expect(await store.edit(peer, mine.id, 'new', outgoing: true), isFalse);
    await store.markDelivered(peer, mine.id);
    expect(await store.edit(peer, mine.id, 'new', outgoing: true), isTrue);
    final first = (await store.controls(peer)).single;
    expect(await store.edit(peer, mine.id, 'newer', outgoing: true), isTrue);
    final second = (await store.controls(peer)).single;
    expect(second.id, isNot(first.id));
    await store.removeControl(peer, first.id);
    expect((await store.controls(peer)).single.id, second.id);

    expect(await store.react(peer, mine.id, '👍', mine: false), isTrue);
    expect(await store.react(peer, mine.id, '👍', mine: false), isFalse);
    for (var i = 0; i < 20; i++) {
      await store.react(peer, mine.id, 'r$i', mine: false);
    }
    final seen = (await store.message(peer, mine.id, outgoing: true))!;
    expect(seen.reactions, hasLength(8));
    expect(seen.reply, (id: 'uuid-1', text: 'quoted secret'));
    expect(seen.edited, isTrue);

    expect(await store.readAll(peer), isTrue);
    expect(await store.readAll(peer), isFalse);
    expect((await store.threads()).single.unread, 0);
    expect(await store.markRead(peer, theirs), isFalse);
    expect(await store.markRead(peer, mine.id), isTrue);

    expect(await store.delete(peer, theirs, outgoing: false), isTrue);
    expect(await store.receive(peer, theirs, 'their text'), isNull);
    expect(
      await store.delete(peer, mine.id, outgoing: true, forPeer: true),
      isTrue,
    );
    expect((await store.page(peer)).messages, isEmpty);
    expect((await store.controls(peer)).single.kind, 'delete');

    final bytes = latin1.decode(
      await File(path.join(directory.path, 'peer_history.sqlite3'))
          .readAsBytes(),
    );
    expect(bytes.contains('secret'), isFalse);
    await store.clear(peer);
    expect(await store.controls(peer), isEmpty);
  });

  testWidgets('a file is sealed, sent until received and kept apart', (
    _,
  ) async {
    final directory = await Directory.systemTemp.createTemp('2pchat-files-');
    addTearDown(() => directory.delete(recursive: true));
    final owner = base64Encode(List.filled(32, 9));
    final peer = base64Encode(List.filled(32, 10));
    final store = await PeerMessageStore.open(_TestProfile(directory));
    addTearDown(store.close);
    await store.bindIdentity(owner);
    String meta(String key) =>
        jsonEncode({'file_name': 'a.bin', 'file_size': 5, 'file_key': key});
    final id = PeerMessageStore.newId();
    final sent = await store.enqueueFile(peer, id, meta('filekeysecret'));
    expect(sent.file?.state, FileState.waiting);
    expect(await store.pending(peer), isEmpty);
    expect((await store.pendingFiles(peer)).single.id, id);

    // The peer saw the offer; the file is still to be sent.
    expect(await store.markRead(peer, id), isTrue);
    expect(await store.pendingFiles(peer), hasLength(1));
    expect(await store.edit(peer, id, 'x', outgoing: true), isFalse);
    await store.markDelivered(peer, id);
    expect(await store.pendingFiles(peer), isEmpty);
    final done = await store.message(peer, id, outgoing: true);
    expect(done?.file?.state, FileState.ready);
    expect(done?.delivered, isTrue);

    final offer = await store.receiveFile(
      peer,
      'in1',
      meta('other'),
      FileState.offered,
    );
    expect(offer.fresh, isTrue);
    final again = await store.receiveFile(
      peer,
      'in1',
      meta('other'),
      FileState.offered,
    );
    expect((again.fresh, again.message?.id), (false, 'in1'));
    // The same ID with another file is not the known file.
    final swapped = await store.receiveFile(
      peer,
      'in1',
      meta('swapped'),
      FileState.offered,
    );
    expect((swapped.fresh, swapped.message), (false, null));
    Future<bool> move(FileState to, List<FileState> from) =>
        store.setFileState(peer, 'in1', to, outgoing: false, from: from);
    expect(await move(FileState.ready, [FileState.receiving]), isFalse);
    expect(await move(FileState.receiving, [FileState.offered]), isTrue);
    expect((await store.receivingFiles(peer)).single.id, 'in1');
    expect(await store.files(peer), hasLength(2));
    final bytes = latin1.decode(
      await File(path.join(directory.path, 'peer_history.sqlite3'))
          .readAsBytes(),
    );
    expect(bytes.contains('filekeysecret'), isFalse);
    expect(bytes.contains('a.bin'), isFalse);
  });

  testWidgets('pins converge on the newer one and search reads sealed text', (
    _,
  ) async {
    final directory = await Directory.systemTemp.createTemp('2pchat-pin-');
    addTearDown(() => directory.delete(recursive: true));
    final owner = base64Encode(List.filled(32, 1));
    final peer = base64Encode(List.filled(32, 200));
    expect(peer.compareTo(owner), greaterThan(0));
    final store = await PeerMessageStore.open(_TestProfile(directory));
    addTearDown(store.close);
    await store.bindIdentity(owner);
    for (var i = 0; i < 90; i++) {
      await store.enqueue(peer, 'Сообщение $i${i == 3 ? ' Иголка' : ''}');
    }
    await store.receive(peer, 'in1', 'theirs');
    final found = await store.search(peer, 'иголка');
    expect(found.single.text, 'Сообщение 3 Иголка');
    expect(await store.search(peer, '  '), isEmpty);
    expect(await store.search(peer, 'сообщение'), hasLength(50));
    expect(await store.search(peer, 'иголка', cancelled: () => true), isEmpty);

    await store.pin(peer, found.single);
    await store.pin(peer, found.single);
    expect((await store.controls(peer)).single.kind, 'pin');
    var pinned = await store.pinned(peer);
    expect((pinned.message?.id, pinned.version), (found.single.id, 2));
    Future<bool> theirs(String? id, int version) =>
        store.peerPinned(peer, id, outgoing: false, version: version);
    expect(await theirs('in1', 1), isFalse);
    // The same version: the greater fingerprint wins, once.
    expect(await theirs('in1', 2), isTrue);
    expect(await theirs('in1', 2), isFalse);
    expect(await store.controls(peer), isEmpty);
    expect((await store.pinned(peer)).message?.text, 'theirs');
    expect(await theirs(null, 0), isTrue);
    pinned = await store.pinned(peer);
    expect((pinned.message, pinned.version), (null, 3));
    await store.pin(peer, found.single);
    expect((await store.pinned(peer)).version, 4);
    await store.delete(peer, found.single.id, outgoing: true);
    expect((await store.pinned(peer)).message, isNull);

    expect((await store.threads()).single.last?.text, 'theirs');
    await store.edit(peer, 'in1', 'changed', outgoing: false);
    expect((await store.threads()).single.last?.text, 'changed');
  });

  testWidgets('a history says nothing about the peers, also an upgraded one', (
    _,
  ) async {
    final directory = await Directory.systemTemp.createTemp('2pchat-v5-');
    addTearDown(() => directory.delete(recursive: true));
    final profile = _TestProfile(directory);
    final file = File(path.join(directory.path, 'peer_history.sqlite3'));
    final owner = base64Encode(List.filled(32, 60));
    final peers = [
      for (var i = 61; i < 64; i++) base64Encode(List.filled(32, i)),
    ];
    void sealed() {
      final bytes = latin1.decode(file.readAsBytesSync());
      for (final name in [owner, ...peers]) {
        expect(bytes.contains(name), isFalse);
      }
    }

    Future<void> check(PeerMessageStore store) async {
      expect((await store.threads()).map((t) => t.peer).toSet(), {
        peers[0],
        peers[1],
      });
      expect((await store.page(peers[0])).messages.map((m) => m.text), [
        'mine',
        'theirs',
      ]);
      expect((await store.pinned(peers[0])).message?.text, 'mine');
      expect((await store.pinned(peers[1])).message?.text, 'hello');
      expect((await store.controls(peers[0])).map((c) => c.kind), ['pin']);
      expect((await store.page(peers[2])).messages, isEmpty);
    }

    var store = await PeerMessageStore.open(profile);
    await store.bindIdentity(owner);
    await store.receive(peers[0], 'a', 'theirs');
    final mine = await store.enqueue(peers[0], 'mine');
    await store.pin(peers[0], mine);
    await store.receive(peers[1], 'b', 'hello');
    await store.peerPinned(peers[1], 'b', outgoing: false, version: 3);
    await check(store);
    // Both at once, for someone new.
    await store.clear(peers[2]);
    await Future.wait([
      store.receive(peers[2], 'c', 'one'),
      store.receive(peers[2], 'd', 'two'),
    ]);
    expect((await store.page(peers[2])).messages, hasLength(2));
    await store.clear(peers[2]);
    await store.close();
    sealed();

    // As version 5 left it.
    final db = await openProfileDatabase(file.path, const HistoryCipher());
    await _openPeers(db, owner, peers);
    for (final row in await db.query('peer_message')) {
      await db.update(
        'peer_message',
        {
          'time_ms': int.parse(
            await const HistoryCipher().open(
              peerMessageTimeScope(
                row['peer'] as String,
                row['message_id'] as String,
                row['outgoing'] == 1,
              ),
              row['sealed_time'] as Uint8List,
            ),
          ),
        },
        where: 'sequence = ?',
        whereArgs: [row['sequence']],
      );
    }
    await db.execute('ALTER TABLE peer_message DROP COLUMN sealed_time');
    await db.execute('ALTER TABLE peer_message DROP COLUMN sealed_expiry');
    for (final column in ['one_time', 'expires_at_ms']) {
      await db.execute('ALTER TABLE peer_message DROP COLUMN $column');
    }
    await db.setVersion(5);
    await db.close();
    expect(latin1.decode(file.readAsBytesSync()), isNot(contains(peers[0])));
    for (var i = 0; i < 2; i++) {
      store = await PeerMessageStore.open(profile);
      await store.bindIdentity(owner);
      await check(store);
      await store.close();
      sealed();
    }
    store = await PeerMessageStore.open(profile);
    addTearDown(store.close);
    await expectLater(store.bindIdentity(peers[0]), throwsA(anything));
    // Who pinned is kept: the greater fingerprint wins.
    expect(
      await store.peerPinned(peers[1], null, outgoing: false, version: 3),
      isFalse,
    );
    expect(
      await store.peerPinned(peers[0], null, outgoing: false, version: 1),
      isTrue,
    );
  });

  testWidgets('a version 1 history opens with its messages read', (_) async {
    final directory = await Directory.systemTemp.createTemp('2pchat-v1-');
    addTearDown(() => directory.delete(recursive: true));
    final profile = _TestProfile(directory);
    final owner = base64Encode(List.filled(32, 7));
    final peer = base64Encode(List.filled(32, 8));
    final id = 'd' * 32;
    var store = await PeerMessageStore.open(profile);
    await store.bindIdentity(owner);
    final oldMessage = await store.receive(peer, id, 'old');
    await store.close();
    // Back to the version 1 layout.
    final db = await openProfileDatabase(
      path.join(directory.path, 'peer_history.sqlite3'),
      const HistoryCipher(),
    );
    await _openPeers(db, owner, {peer});
    for (final row in await db.query('peer_message')) {
      await db.update(
        'peer_message',
        {
          'time_ms': int.parse(
            await const HistoryCipher().open(
              peerMessageTimeScope(
                peer,
                row['message_id'] as String,
                row['outgoing'] == 1,
              ),
              row['sealed_time'] as Uint8List,
            ),
          ),
        },
        where: 'sequence = ?',
        whereArgs: [row['sequence']],
      );
    }
    for (final column in [
      'is_read',
      'edited',
      'deleted',
      'sealed_reply',
      'sealed_reactions',
      'sealed_file',
      'file_state',
      'notice',
      'one_time',
      'expires_at_ms',
      'sealed_time',
      'sealed_expiry',
    ]) {
      await db.execute('ALTER TABLE peer_message DROP COLUMN $column');
    }
    await db.execute('DROP TABLE peer_control');
    await db.execute('DROP TABLE peer_pin');
    await db.setVersion(1);
    await db.close();

    store = await PeerMessageStore.open(profile);
    addTearDown(store.close);
    final message = (await store.page(peer)).messages.single;
    expect(message.text, 'old');
    expect(
      message.time.millisecondsSinceEpoch,
      oldMessage!.time.millisecondsSinceEpoch,
    );
    expect((await store.threads()).single.unread, 0);
    expect(await store.readAll(peer), isFalse);
    expect(await store.delete(peer, id, outgoing: false), isTrue);
  });
}

/// Names the peers and the owner openly, as versions before 6 did.
Future<void> _openPeers(
  Database db,
  String owner,
  Iterable<String> peers,
) async {
  await db.execute(
    'CREATE TABLE profile_identity (singleton INTEGER PRIMARY KEY '
    'CHECK (singleton = 1), fingerprint TEXT NOT NULL)',
  );
  await db.insert('profile_identity', {'singleton': 1, 'fingerprint': owner});
  for (final row in await db.query('peer_index')) {
    final id = row['id'] as String;
    final peer = await const HistoryCipher().open(
      peerIndexScope(id),
      row['sealed'] as Uint8List,
    );
    expect(peers, contains(peer));
    await db.update(
      'peer_pin',
      {'actor': peer},
      where: "peer = ? AND actor = 'peer'",
      whereArgs: [id],
    );
    for (final table in ['peer_message', 'peer_control', 'peer_pin']) {
      await db.update(
        table,
        {'peer': peer},
        where: 'peer = ?',
        whereArgs: [id],
      );
    }
  }
  await db.update('peer_pin', {'actor': owner}, where: "actor = 'me'");
  await db.execute('DROP TABLE peer_index');
  await db.execute('DROP TABLE profile_owner');
}

class _TestProfile extends PreviewProfile {
  const _TestProfile(this.folder);

  final Directory folder;

  @override
  Future<Directory> directory() async => folder;
}
