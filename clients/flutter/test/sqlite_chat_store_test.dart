import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as path;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:twopchat_preview/chat/sqlite_chat_store.dart';
import 'package:twopchat_preview/peer/history_cipher.dart';
import 'package:twopchat_preview/profile/profile_database.dart';

/// Stands in for the platform's cipher: it hides the text and opens it only
/// under the scope it was sealed with, as the real one does.
class _TestCipher extends HistoryCipher {
  const _TestCipher();

  @override
  Future<Uint8List> seal(
    String scope,
    String text, {
    required bool create,
  }) async => Uint8List.fromList([
    for (final byte in utf8.encode(jsonEncode([scope, text]))) byte ^ 0x5a,
  ]);

  @override
  Future<String> open(String scope, Uint8List cipher) async {
    final value = jsonDecode(
      utf8.decode([for (final byte in cipher) byte ^ 0x5a]),
    ) as List;
    if (value[0] != scope) throw StateError('sealed for another place');
    return value[1] as String;
  }
}

Future<SqliteChatStore> _open(String path) =>
    SqliteChatStore.open(path, cipher: const _TestCipher());

/// The bytes of the database file hold none of [texts].
Future<void> _noClearText(String databasePath, List<String> texts) async {
  final bytes = await File(databasePath).readAsBytes();
  final raw = latin1.decode(bytes, allowInvalid: true);
  for (final text in texts) {
    expect(raw.contains(text), isFalse, reason: '"$text" is in the clear');
  }
}

void main() {
  test('persists history, pages by message ID, and isolates chats', () async {
    final directory = await Directory.systemTemp.createTemp('2pchat-test-');
    addTearDown(() => directory.delete(recursive: true));
    final databasePath = path.join(directory.path, 'test.sqlite3');
    final store = await _open(databasePath);
    late final int savedId;
    late final int projectId;
    try {
      final saved = (await store.listConversations()).single;
      expect(saved.title, isNull);
      savedId = saved.id;
      projectId = (await store.createConversation('Project')).id;
      await expectLater(
        store.appendMessage(savedId, ' \n '),
        throwsArgumentError,
      );
      for (var number = 1; number <= 43; number++) {
        await store.appendMessage(savedId, 'Message $number');
      }
      await store.appendMessage(projectId, 'Own history');
    } finally {
      await store.close();
    }

    final reopened = await _open(databasePath);
    addTearDown(reopened.close);
    final chats = await reopened.listConversations();
    expect(chats.map((chat) => chat.lastMessage?.body), [
      'Own history',
      'Message 43',
    ]);
    expect(chats.first.title, 'Project');
    final latest = await reopened.readMessages(savedId);
    expect(latest.messages.length, 40);
    expect(latest.hasMore, isTrue);
    final older = await reopened.readMessages(
      savedId,
      beforeId: latest.messages.last.id,
    );
    expect(older.hasMore, isFalse);
    expect(older.messages.map((message) => message.body), [
      'Message 3',
      'Message 2',
      'Message 1',
    ]);
    expect(
      (await reopened.readMessages(projectId)).messages.single.body,
      'Own history',
    );
    await _noClearText(databasePath, ['Own history', 'Message 4', 'Project']);
  });

  test('keeps sealed attachments with their key, not a clear path', () async {
    final directory = await Directory.systemTemp.createTemp('2pchat-media-');
    addTearDown(() => directory.delete(recursive: true));
    final databasePath = path.join(directory.path, 'test.sqlite3');
    final store = await _open(databasePath);
    final chatId = (await store.listConversations()).single.id;
    await store.appendAttachment(
      chatId,
      body: 'caption',
      attachmentMeta: '{"file_key":"secret-meta"}',
      attachmentName: 'holiday-photo.jpg',
      attachmentMimeType: 'image/jpeg',
      attachmentSize: 1234,
    );
    await store.close();

    final reopened = await _open(databasePath);
    addTearDown(reopened.close);
    final message = (await reopened.readMessages(chatId)).messages.single;
    expect(message.body, 'caption');
    expect(message.hasAttachment, isTrue);
    expect(message.attachmentMeta, '{"file_key":"secret-meta"}');
    expect(message.attachmentPath, isNull);
    expect(message.attachmentName, 'holiday-photo.jpg');
    expect(message.attachmentMimeType, 'image/jpeg');
    expect(message.attachmentSize, 1234);
    expect(await reopened.legacyAttachments(), isEmpty);
    await _noClearText(databasePath, [
      'caption',
      'holiday-photo',
      'secret-meta',
    ]);
  });

  test(
    'seals message timestamps while preserving them across reopen',
    () async {
      final directory = await Directory.systemTemp.createTemp('2pchat-times-');
      addTearDown(() => directory.delete(recursive: true));
      final databasePath = path.join(directory.path, 'test.sqlite3');
      final store = await _open(databasePath);
      final conversationId = (await store.listConversations()).single.id;
      final appended = await store.appendMessage(conversationId, 'timed text');
      await store.close();

      sqfliteFfiInit();
      final raw = await openProfileDatabase(databasePath, const _TestCipher());
      final row = (await raw.query('message')).single;
      expect(row['time_ms'], 0);
      expect(row['sealed_time'], isNotNull);
      expect(
        await const _TestCipher().open(
          'local/message/${appended.id}/time',
          row['sealed_time'] as Uint8List,
        ),
        appended.time.millisecondsSinceEpoch.toString(),
      );
      await raw.close();

      final reopened = await _open(databasePath);
      addTearDown(reopened.close);
      expect(
        (await reopened.readMessages(conversationId)).messages.single.time,
        appended.time,
      );
      expect(
        (await reopened.listConversations()).single.lastMessage?.time,
        appended.time,
      );
    },
  );

  test('a sealed value cannot be moved to another message', () async {
    final directory = await Directory.systemTemp.createTemp('2pchat-bind-');
    addTearDown(() => directory.delete(recursive: true));
    final databasePath = path.join(directory.path, 'test.sqlite3');
    final store = await _open(databasePath);
    final chatId = (await store.listConversations()).single.id;
    await store.appendMessage(chatId, 'first');
    await store.appendMessage(chatId, 'second');
    await store.close();
    sqfliteFfiInit();
    final raw = await openProfileDatabase(databasePath, const _TestCipher());
    final rows = await raw.query('message', orderBy: 'id');
    await raw.update(
      'message',
      {'sealed_body': rows.first['sealed_body']},
      where: 'id = ?',
      whereArgs: [rows.last['id']],
    );
    await raw.close();
    final reopened = await _open(databasePath);
    addTearDown(reopened.close);
    await expectLater(reopened.readMessages(chatId), throwsStateError);
  });

  test('an earlier version\'s clear chats are sealed when opened', () async {
    final directory = await Directory.systemTemp.createTemp('2pchat-old-');
    addTearDown(() => directory.delete(recursive: true));
    final databasePath = path.join(directory.path, 'test.sqlite3');
    // Version 2, as it was written before.
    sqfliteFfiInit();
    final old = await databaseFactoryFfi.openDatabase(
      databasePath,
      options: OpenDatabaseOptions(
        version: 2,
        onCreate: (db, _) async {
          await db.execute(
            'CREATE TABLE conversation (id INTEGER PRIMARY KEY, title TEXT)',
          );
          await db.execute('''
            CREATE TABLE message (
              id INTEGER PRIMARY KEY,
              conversation_id INTEGER NOT NULL REFERENCES conversation(id),
              body TEXT NOT NULL,
              time_ms INTEGER NOT NULL,
              attachment_path TEXT,
              attachment_name TEXT,
              attachment_mime TEXT,
              attachment_size INTEGER
            )
          ''');
        },
      ),
    );
    await old.insert('conversation', {'id': 1, 'title': null});
    await old.insert('conversation', {'id': 2, 'title': 'Diary'});
    await old.insert('message', {
      'conversation_id': 2,
      'body': 'dear diary',
      'time_ms': 1,
    });
    final clear = File(path.join(directory.path, 'clear-photo.png'));
    await clear.writeAsBytes([1, 2, 3]);
    await old.insert('message', {
      'conversation_id': 1,
      'body': 'look',
      'time_ms': 2,
      'attachment_path': clear.path,
      'attachment_name': 'beach.png',
      'attachment_mime': 'image/png',
      'attachment_size': 3,
    });
    await old.close();

    final store = await _open(databasePath);
    addTearDown(store.close);
    final chats = await store.listConversations();
    expect(chats.map((chat) => chat.title), [null, 'Diary']);
    expect(chats.last.lastMessage?.body, 'dear diary');
    final photo = (await store.readMessages(1)).messages.single;
    expect(photo.time, DateTime.fromMillisecondsSinceEpoch(2, isUtc: true));
    expect(photo.body, 'look');
    expect(photo.attachmentName, 'beach.png');
    expect(photo.attachmentPath, clear.path);
    expect(photo.attachmentMeta, isNull);
    await _noClearText(databasePath, ['dear diary', 'Diary', 'beach']);

    // The engine seals the clear copy; then only its metadata is kept.
    final legacy = await store.legacyAttachments();
    expect(legacy, [
      (messageId: photo.id, path: clear.path, name: 'beach.png'),
    ]);
    await store.sealAttachment(photo.id, '{"sealed":"meta"}');
    final sealed = (await store.readMessages(1)).messages.single;
    expect(sealed.attachmentPath, isNull);
    expect(sealed.attachmentMeta, '{"sealed":"meta"}');
    expect(sealed.attachmentName, 'beach.png');
    expect(await store.legacyAttachments(), isEmpty);
  });
}
