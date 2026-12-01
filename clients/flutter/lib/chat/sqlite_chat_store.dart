import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'chat_store.dart';

class SqliteChatStore implements ChatStore {
  SqliteChatStore._(this._database);

  static const _pageSize = 40;
  final Database _database;

  static Future<SqliteChatStore> open(String path) async {
    sqfliteFfiInit();
    final database = await databaseFactoryFfi.openDatabase(
      path,
      options: OpenDatabaseOptions(
        version: 1,
        onConfigure: (db) => db.execute('PRAGMA foreign_keys = ON'),
        onCreate: (db, _) async {
          await db.execute('''
            CREATE TABLE conversation (
              id INTEGER PRIMARY KEY,
              title TEXT
            )
          ''');
          await db.execute('''
            CREATE TABLE message (
              id INTEGER PRIMARY KEY,
              conversation_id INTEGER NOT NULL REFERENCES conversation(id),
              body TEXT NOT NULL CHECK (length(body) > 0),
              time_ms INTEGER NOT NULL
            )
          ''');
          await db.execute('''
            CREATE INDEX message_by_conversation
              ON message (conversation_id, id DESC)
          ''');
          await db.insert('conversation', {'id': 1, 'title': null});
        },
      ),
    );
    return SqliteChatStore._(database);
  }

  @override
  Future<List<Conversation>> listConversations() async {
    final rows = await _database.rawQuery('''
      SELECT c.id, c.title, m.id AS message_id, m.body, m.time_ms
      FROM conversation AS c
      LEFT JOIN message AS m ON m.id = (
        SELECT id FROM message WHERE conversation_id = c.id
        ORDER BY id DESC LIMIT 1
      )
      ORDER BY m.id DESC, c.id DESC
    ''');
    return rows
        .map((row) {
          final messageId = row['message_id'] as int?;
          return Conversation(
            id: row['id'] as int,
            title: row['title'] as String?,
            lastMessage: messageId == null ? null : _message(row, messageId),
          );
        })
        .toList(growable: false);
  }

  @override
  Future<Conversation> createConversation(String title) async {
    final cleanedTitle = _nonBlank(title);
    final id = await _database.insert('conversation', {'title': cleanedTitle});
    return Conversation(id: id, title: cleanedTitle, lastMessage: null);
  }

  @override
  Future<MessagePage> readMessages(int conversationId, {int? beforeId}) async {
    final rows = await _database.query(
      'message',
      where: beforeId == null
          ? 'conversation_id = ?'
          : 'conversation_id = ? AND id < ?',
      whereArgs: [conversationId, ?beforeId],
      orderBy: 'id DESC',
      limit: _pageSize + 1,
    );
    return (
      messages: rows
          .take(_pageSize)
          .map((row) => _message(row, row['id'] as int))
          .toList(growable: false),
      hasMore: rows.length > _pageSize,
    );
  }

  @override
  Future<ChatMessage> appendMessage(int conversationId, String text) async {
    final body = _nonBlank(text);
    final time = DateTime.fromMillisecondsSinceEpoch(
      DateTime.now().millisecondsSinceEpoch,
      isUtc: true,
    );
    final id = await _database.insert('message', {
      'conversation_id': conversationId,
      'body': body,
      'time_ms': time.millisecondsSinceEpoch,
    });
    return ChatMessage(id: id, body: body, time: time);
  }

  @override
  Future<void> close() => _database.close();

  static ChatMessage _message(Map<String, Object?> row, int id) => ChatMessage(
    id: id,
    body: row['body'] as String,
    time: DateTime.fromMillisecondsSinceEpoch(
      row['time_ms'] as int,
      isUtc: true,
    ),
  );

  static String _nonBlank(String text) {
    final cleaned = text.trim();
    if (cleaned.isEmpty) throw ArgumentError('Text is required');
    return cleaned;
  }
}
