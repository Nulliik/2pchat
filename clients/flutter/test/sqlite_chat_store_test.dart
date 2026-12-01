import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as path;
import 'package:twopchat_preview/chat/sqlite_chat_store.dart';

void main() {
  test('persists history, pages by message ID, and isolates chats', () async {
    final directory = await Directory.systemTemp.createTemp('2pchat-test-');
    addTearDown(() => directory.delete(recursive: true));
    final databasePath = path.join(directory.path, 'test.sqlite3');
    final store = await SqliteChatStore.open(databasePath);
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

    final reopened = await SqliteChatStore.open(databasePath);
    addTearDown(reopened.close);
    final chats = await reopened.listConversations();
    expect(chats.map((chat) => chat.lastMessage?.body), [
      'Own history',
      'Message 43',
    ]);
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
  });
}
