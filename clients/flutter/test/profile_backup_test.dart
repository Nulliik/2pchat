import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as path;
import 'package:twopchat_preview/chat/sqlite_chat_store.dart';
import 'package:twopchat_preview/peer/history_cipher.dart';
import 'package:twopchat_preview/peer/native_peer_api.dart';
import 'package:twopchat_preview/peer/peer_message_store.dart';
import 'package:twopchat_preview/profile/backup/profile_backup.dart';
import 'package:twopchat_preview/profile/contact_book.dart';
import 'package:twopchat_preview/profile/preview_profile.dart';
import 'package:twopchat_preview/profile/sealed_text.dart';

/// Seals like the system of one device: another one cannot open it.
class _DeviceCipher extends HistoryCipher {
  const _DeviceCipher(this.device);
  final int device;

  @override
  Future<Uint8List> seal(
    String scope,
    String text, {
    required bool create,
  }) async => Uint8List.fromList([
    for (final byte in utf8.encode(jsonEncode([device, scope, text])))
      byte ^ 0x5a,
  ]);

  @override
  Future<String> open(String scope, Uint8List cipher) async {
    final value = jsonDecode(
      utf8.decode([for (final byte in cipher) byte ^ 0x5a]),
    ) as List;
    if (value[0] != device || value[1] != scope) throw StateError('sealed');
    return value[2] as String;
  }
}

class _Profile extends PreviewProfile {
  const _Profile(this.folder);
  final Directory folder;

  @override
  Future<Directory> directory() async => folder;
}

/// A backup in memory, read in small parts.
class _Memory implements BackupSink, BackupSource {
  final entries = <(String, BytesBuilder)>[];
  final kept = <String>[];
  var _at = -1;
  var _read = 0;

  @override
  Future<void> begin(String name) async => entries.add((name, BytesBuilder()));

  @override
  Future<void> add(Uint8List data) async => entries.last.$2.add(data);

  @override
  Future<String?> next() async {
    _read = 0;
    return ++_at < entries.length ? entries[_at].$1 : null;
  }

  @override
  Future<Uint8List?> read() async {
    final data = entries[_at].$2.toBytes();
    if (_read >= data.length) return null;
    final end = (_read + 100).clamp(0, data.length);
    final part = data.sublist(_read, end);
    _read = end;
    return part;
  }

  @override
  Future<void> keep(String name) async => kept.add(name);

  String text(String name) =>
      utf8.decode(entries.singleWhere((e) => e.$1 == name).$2.toBytes());
}

const _old = _DeviceCipher(1);
const _new = _DeviceCipher(2);
final _me = base64Encode(List.filled(32, 1));
final _friend = base64Encode(List.filled(32, 2));

void main() {
  late Directory from;
  late Directory to;

  setUp(() async {
    from = await Directory.systemTemp.createTemp('2pchat-from-');
    to = await Directory.systemTemp.createTemp('2pchat-to-');
  });
  tearDown(() async {
    await from.delete(recursive: true);
    await to.delete(recursive: true);
  });

  Future<int> write(
    _Memory backup, {
    Future<void> Function(PeerMessageStore store)? history,
    Future<void> Function(SqliteChatStore store)? local,
  }) async {
    final store = await PeerMessageStore.open(_Profile(from), cipher: _old);
    final chats = await SqliteChatStore.open(
      path.join(from.path, localChatsFile),
      cipher: _old,
    );
    try {
      await store.bindIdentity(_me);
      await history?.call(store);
      await local?.call(chats);
      return await writeProfile(
        from,
        backup,
        owner: _me,
        history: store.database,
        localChats: chats.database,
        cipher: _old,
      );
    } finally {
      await store.close();
      await chats.close();
    }
  }

  Future<void> read(_Memory backup) =>
      readProfile(to, backup, owner: _me, cipher: _new);

  test('history, contacts and local chats open on another device', () async {
    final backup = _Memory();
    final reply = PeerMessageStore.newId();
    final gone = PeerMessageStore.newId();
    await ContactBook(_Profile(from), cipher: _old).saveRecord(
      _friend,
      'Friend',
      route: 'yggdrasil',
      endpoints: ['[200::1]:1'],
    );
    expect(
      await write(
        backup,
        history: (store) async {
          for (var i = 0; i < 450; i++) {
            await store.receive(
              _friend,
              PeerMessageStore.newId(),
              'message $i',
            );
          }
          await store.receive(_friend, reply, 'Привет 👋');
          await store.enqueue(
            _friend,
            'answer',
            reply: (id: reply, text: 'Привет 👋'),
          );
          await store.receive(_friend, gone, 'deleted');
          await store.delete(_friend, gone, outgoing: false);
        },
        local: (store) async {
          final chat = await store.createConversation('Notes');
          await store.appendMessage(chat.id, 'a note');
        },
      ),
      0,
    );
    await read(backup);

    final store = await PeerMessageStore.open(_Profile(to), cipher: _new);
    addTearDown(store.close);
    // The history belongs to this identity only.
    await expectLater(store.bindIdentity(_friend), throwsA(isA<PeerFailure>()));
    await store.bindIdentity(_me);
    final page = await store.page(_friend);
    expect(page.messages.first.text, 'answer');
    expect(page.messages.first.reply?.text, 'Привет 👋');
    expect(page.messages[1].text, 'Привет 👋');
    expect(page.messages[2].text, 'message 449');
    var count = page.messages.length;
    for (var last = page; last.hasMore;) {
      last = await store.page(_friend, before: last.messages.last.sequence);
      count += last.messages.length;
    }
    expect(count, 452);
    // A deleted message that comes again is known.
    expect(await store.receive(_friend, gone, 'deleted'), isNull);

    final contact = (await ContactBook(
      _Profile(to),
      cipher: _new,
    ).records()).single;
    expect(contact.name, 'Friend');
    expect(contact.endpoints, ['[200::1]:1']);

    final chats = await SqliteChatStore.open(
      path.join(to.path, localChatsFile),
      cipher: _new,
    );
    addTearDown(chats.close);
    final notes = (await chats.listConversations()).first;
    expect(notes.title, 'Notes');
    expect(notes.lastMessage?.body, 'a note');
  });

  test('messages to be seen once are left out until they are seen', () async {
    final backup = _Memory();
    await write(
      backup,
      history: (store) async {
        await store.receive(
          _friend,
          PeerMessageStore.newId(),
          'only once',
          oneTime: true,
        );
        await store.receiveFile(
          _friend,
          PeerMessageStore.newId(),
          jsonEncode({
            'file_name': 'secret.png',
            'file_size': 10,
            'view_once': true,
          }),
          FileState.ready,
        );
        await store.receive(_friend, PeerMessageStore.newId(), 'as usual');
      },
    );
    final rows = backup.text('rows/$historyFile');
    expect(rows, contains('as usual'));
    expect(rows, isNot(contains('only once')));
    expect(rows, isNot(contains('secret.png')));
  });

  test('settings and keys are sealed again; the code stays', () async {
    final hex = List.filled(32, '02').join();
    Future<void> put(String name, List<int> data) async {
      final file = File(path.join(from.path, name));
      await file.parent.create(recursive: true);
      await file.writeAsBytes(data);
    }

    Future<List<int>> pieces(String scope, List<String> texts) async =>
        SealedText.join([
          for (final (i, text) in texts.indexed)
            await _old.seal('$scope/$i/${texts.length}', text, create: true),
        ]);

    await put('group-key', await _old.seal('group-key-v1', 'k', create: true));
    await put(
      'route-key-yggdrasil',
      await _old.seal('route-key/yggdrasil', 'mesh', create: true),
    );
    await put(
      'profiles-shown/$hex',
      await pieces('profile/$_friend', ['a', 'b']),
    );
    await put('contact-choices.json', utf8.encode('{}'));
    await put('introduced', utf8.encode('1'));
    await put('app-lock', await pieces('app-lock', ['code']));
    await put('traffic', await pieces('traffic', ['1']));
    await put('peer_history.lock', const []);

    final backup = _Memory();
    await write(backup);
    await backup.begin('state/files/out-1');
    await read(backup);
    expect(backup.kept, ['state/files/out-1']);

    Future<Uint8List> got(String name) =>
        File(path.join(to.path, name)).readAsBytes();
    expect(await _new.open('group-key-v1', await got('group-key')), 'k');
    expect(
      await _new.open('route-key/yggdrasil', await got('route-key-yggdrasil')),
      'mesh',
    );
    final shown = SealedText.pieces(
      'profile/$_friend',
      await got('profiles-shown/$hex'),
    );
    expect(await _new.open(shown[1].$1, shown[1].$2), 'b');
    expect(utf8.decode(await got('introduced')), '1');
    for (final name in ['app-lock', 'traffic', 'peer_history.lock']) {
      expect(await File(path.join(to.path, name)).exists(), isFalse);
    }
  });

  test('a message that cannot be opened does not stop the backup', () async {
    final backup = _Memory();
    final unread = await write(
      backup,
      history: (store) async {
        await store.receive(_friend, PeerMessageStore.newId(), 'damaged');
        await store.receive(_friend, PeerMessageStore.newId(), 'fine');
        await store.database.rawUpdate(
          'UPDATE peer_message SET encrypted_body = ? WHERE sequence = 1',
          [
            Uint8List.fromList([1, 2, 3]),
          ],
        );
      },
    );
    expect(unread, 1);
    expect(backup.text('rows/$historyFile'), contains('fine'));
  });

  test('what does not belong into a profile is refused', () async {
    Future<_Memory> changed(String name, String Function(String) edit) async {
      final backup = _Memory();
      await write(backup);
      final at = backup.entries.indexWhere((e) => e.$1 == name);
      final text = backup.text(name);
      backup.entries[at] = (name, BytesBuilder()..add(utf8.encode(edit(text))));
      return backup;
    }

    const history = 'rows/$historyFile';
    for (final edit in <String Function(String)>[
      (text) => text.replaceFirst('"version":9', '"version":10'),
      (text) => text.replaceFirst('CREATE INDEX', 'DROP TABLE'),
      (text) => text.replaceFirst('"table":"', '"table":"x\\" '),
      (text) => text.substring(0, text.length - 5),
      (_) => '',
    ]) {
      final backup = await changed(history, edit);
      await expectLater(read(backup), throwsA(isA<PeerFailure>()));
      await to.delete(recursive: true);
      await to.create();
    }

    final incomplete = _Memory();
    await write(incomplete);
    incomplete.entries.removeWhere((e) => e.$1 == history);
    await expectLater(read(incomplete), throwsA(isA<PeerFailure>()));
    await to.delete(recursive: true);
    await to.create();

    final foreign = _Memory();
    await write(foreign);
    for (final name in ['plain/../outside', 'plain/app-lock', 'other/x']) {
      await foreign.begin(name);
      await foreign.add(utf8.encode('x'));
    }
    await read(foreign);
    expect(await File(path.join(to.parent.path, 'outside')).exists(), isFalse);
    expect(await File(path.join(to.path, 'app-lock')).exists(), isFalse);
  });
}
