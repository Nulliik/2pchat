import 'dart:convert';
import 'dart:typed_data';

import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../peer/history_cipher.dart';
import '../profile/profile_database.dart';
import 'chat_store.dart';

/// The local chats, sealed like the history with contacts: titles, texts and
/// what is known of attachments. The attachments themselves are sealed files of
/// the engine; this store keeps their metadata, which holds their keys.
///
/// Each sealed value is bound to its row, so none can be moved to another.
/// SQLCipher also protects the links and ordering on disk.
class SqliteChatStore implements ChatStore {
  SqliteChatStore._(this._database, this._cipher);

  /// Of the layout.
  static const version = 4;

  static const _pageSize = 40;
  final Database _database;
  final HistoryCipher _cipher;

  /// For a backup, which copies the rows.
  Database get database => _database;

  static Future<SqliteChatStore> open(
    String path, {
    HistoryCipher cipher = const HistoryCipher(),
  }) async {
    var sealed = false;
    final database = await openProfileDatabase(
      path,
      cipher,
      options: OpenDatabaseOptions(
        version: version,
        onConfigure: (db) async {
          await db.execute('PRAGMA foreign_keys = ON');
          // Freed pages are overwritten: no earlier clear text stays in them.
          await db.execute('PRAGMA secure_delete = ON');
        },
        onUpgrade: (db, oldVersion, newVersion) async {
          if (oldVersion < 2) {
            await db.execute('DROP INDEX IF EXISTS message_by_conversation');
            await db.execute('ALTER TABLE message RENAME TO message_v1');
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
            await db.execute('''
              INSERT INTO message (id, conversation_id, body, time_ms)
              SELECT id, conversation_id, body, time_ms FROM message_v1
            ''');
            await db.execute('DROP TABLE message_v1');
            await db.execute('''
              CREATE INDEX message_by_conversation
                ON message (conversation_id, id DESC)
            ''');
          }
          if (oldVersion < 3) {
            await _seal(db, cipher);
            sealed = true;
          }
          if (oldVersion < 4) {
            await _sealTimes(db, cipher);
            sealed = true;
          }
        },
        onCreate: (db, _) async {
          await db.execute('''
            CREATE TABLE conversation (
              id INTEGER PRIMARY KEY,
              title TEXT,
              sealed_title BLOB
            )
          ''');
          await db.execute('''
            CREATE TABLE message (
              id INTEGER PRIMARY KEY,
              conversation_id INTEGER NOT NULL REFERENCES conversation(id),
              body TEXT NOT NULL,
              time_ms INTEGER NOT NULL,
              attachment_path TEXT,
              attachment_name TEXT,
              attachment_mime TEXT,
              attachment_size INTEGER,
              sealed_body BLOB,
              sealed_attachment BLOB,
              sealed_time BLOB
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
    // Rewritten without the pages that held the clear text.
    if (sealed) await database.execute('VACUUM');
    return SqliteChatStore._(database, cipher);
  }

  /// Seals what an earlier version kept in the clear. Clear attachment files
  /// stay named until the engine seals them; see [legacyAttachments].
  static Future<void> _seal(DatabaseExecutor db, HistoryCipher cipher) async {
    await db.execute('ALTER TABLE conversation ADD COLUMN sealed_title BLOB');
    await db.execute('ALTER TABLE message ADD COLUMN sealed_body BLOB');
    await db.execute('ALTER TABLE message ADD COLUMN sealed_attachment BLOB');
    for (final row in await db.query(
      'conversation',
      where: 'title IS NOT NULL',
    )) {
      final id = row['id'] as int;
      await db.update(
        'conversation',
        {
          'title': null,
          'sealed_title': await _sealText(
            cipher,
            _titleScope(id),
            row['title'] as String,
          ),
        },
        where: 'id = ?',
        whereArgs: [id],
      );
    }
    for (final row in await db.query('message')) {
      final id = row['id'] as int;
      final name = row['attachment_name'] as String?;
      final path = row['attachment_path'] as String?;
      await db.update(
        'message',
        {
          'body': '',
          'sealed_body': await _sealText(
            cipher,
            _bodyScope(id),
            row['body'] as String,
          ),
          if (name != null || path != null)
            'sealed_attachment': await _sealText(
              cipher,
              _attachmentScope(id),
              jsonEncode({
                'name': name ?? '',
                'mime': row['attachment_mime'] as String? ?? '',
                'size': row['attachment_size'] as int? ?? 0,
              }),
            ),
          'attachment_name': null,
          'attachment_mime': null,
          'attachment_size': null,
        },
        where: 'id = ?',
        whereArgs: [id],
      );
    }
  }

  static Future<void> _sealTimes(
    DatabaseExecutor db,
    HistoryCipher cipher,
  ) async {
    await db.execute('ALTER TABLE message ADD COLUMN sealed_time BLOB');
    final rows = await db.query('message', columns: ['id', 'time_ms']);
    for (var i = 0; i < rows.length; i++) {
      final id = rows[i]['id'] as int;
      await db.update(
        'message',
        {
          'time_ms': 0,
          'sealed_time': await cipher.seal(
            _timeScope(id),
            (rows[i]['time_ms'] as int).toString(),
            create: i == 0,
          ),
        },
        where: 'id = ?',
        whereArgs: [id],
      );
    }
  }

  static String _titleScope(int id) => 'local/conversation/$id/title';
  static String _bodyScope(int id) => 'local/message/$id/body';
  static String _attachmentScope(int id) => 'local/message/$id/attachment';
  static String _timeScope(int id) => 'local/message/$id/time';

  static Future<Uint8List?> _sealText(
    HistoryCipher cipher,
    String scope,
    String text,
  ) async => text.isEmpty ? null : cipher.seal(scope, text, create: true);

  Future<String?> _openText(String scope, Object? sealed) async =>
      sealed is Uint8List ? _cipher.open(scope, sealed) : null;

  @override
  Future<List<Conversation>> listConversations() async {
    final rows = await _database.rawQuery('''
      SELECT c.id, c.title, c.sealed_title, m.id AS message_id, m.body,
             m.time_ms, m.sealed_time, m.attachment_path,
             m.sealed_body, m.sealed_attachment
      FROM conversation AS c
      LEFT JOIN message AS m ON m.id = (
        SELECT id FROM message WHERE conversation_id = c.id
        ORDER BY id DESC LIMIT 1
      )
      ORDER BY m.id DESC, c.id DESC
    ''');
    return [
      for (final row in rows)
        Conversation(
          id: row['id'] as int,
          title:
              await _openText(
                _titleScope(row['id'] as int),
                row['sealed_title'],
              ) ??
              row['title'] as String?,
          lastMessage: switch (row['message_id']) {
            final int id => await _message(row, id),
            _ => null,
          },
        ),
    ];
  }

  @override
  Future<Conversation> createConversation(String title) async {
    final cleanedTitle = _nonBlank(title);
    final id = await _database.transaction((db) async {
      final id = await db.insert('conversation', {'title': null});
      await db.update(
        'conversation',
        {
          'sealed_title': await _sealText(
            _cipher,
            _titleScope(id),
            cleanedTitle,
          ),
        },
        where: 'id = ?',
        whereArgs: [id],
      );
      return id;
    });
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
      messages: List<ChatMessage>.unmodifiable([
        for (final row in rows.take(_pageSize))
          await _message(row, row['id'] as int),
      ]),
      hasMore: rows.length > _pageSize,
    );
  }

  @override
  Future<ChatMessage> appendMessage(int conversationId, String text) async {
    final body = _nonBlank(text);
    final time = _now();
    final id = await _insert(conversationId, time, body: body);
    return ChatMessage(id: id, body: body, time: time);
  }

  @override
  Future<ChatMessage> appendAttachment(
    int conversationId, {
    required String body,
    required String attachmentMeta,
    required String attachmentName,
    required String attachmentMimeType,
    required int attachmentSize,
  }) async {
    final cleanedBody = body.trim();
    final name = _nonBlank(attachmentName);
    final time = _now();
    final id = await _insert(
      conversationId,
      time,
      body: cleanedBody,
      attachment: {
        'meta': attachmentMeta,
        'name': name,
        'mime': attachmentMimeType,
        'size': attachmentSize,
      },
    );
    return ChatMessage(
      id: id,
      body: cleanedBody,
      time: time,
      attachmentMeta: attachmentMeta,
      attachmentName: name,
      attachmentMimeType: attachmentMimeType,
      attachmentSize: attachmentSize,
    );
  }

  Future<int> _insert(
    int conversationId,
    DateTime time, {
    required String body,
    Map<String, Object?>? attachment,
  }) => _database.transaction((db) async {
    // The ID binds the sealed values, so the row comes first.
    final id = await db.insert('message', {
      'conversation_id': conversationId,
      'body': '',
      'time_ms': 0,
    });
    await db.update(
      'message',
      {
        'sealed_time': await _cipher.seal(
          _timeScope(id),
          time.millisecondsSinceEpoch.toString(),
          create: true,
        ),
        'sealed_body': await _sealText(_cipher, _bodyScope(id), body),
        if (attachment != null)
          'sealed_attachment': await _sealText(
            _cipher,
            _attachmentScope(id),
            jsonEncode(attachment),
          ),
      },
      where: 'id = ?',
      whereArgs: [id],
    );
    return id;
  });

  @override
  Future<List<LegacyAttachment>> legacyAttachments() async => [
    for (final row in await _database.query(
      'message',
      columns: ['id', 'attachment_path', 'sealed_attachment'],
      where: 'attachment_path IS NOT NULL',
    ))
      (
        messageId: row['id'] as int,
        path: row['attachment_path'] as String,
        name:
            (await _attachment(
              row['id'] as int,
              row['sealed_attachment'],
            ))?.name ??
            'file',
      ),
  ];

  @override
  Future<void> sealAttachment(int messageId, String? meta) =>
      _database.transaction((db) async {
        final rows = await db.query(
          'message',
          columns: ['sealed_attachment'],
          where: 'id = ?',
          whereArgs: [messageId],
        );
        if (rows.isEmpty) return;
        final known = await _attachment(
          messageId,
          rows.single['sealed_attachment'],
        );
        await db.update(
          'message',
          {
            'attachment_path': null,
            'sealed_attachment': await _sealText(
              _cipher,
              _attachmentScope(messageId),
              jsonEncode({
                'meta': ?meta,
                'name': known?.name ?? 'file',
                'mime': known?.mime ?? '',
                'size': known?.size ?? 0,
              }),
            ),
          },
          where: 'id = ?',
          whereArgs: [messageId],
        );
      });

  @override
  Future<void> close() => _database.close();

  Future<_Attachment?> _attachment(int id, Object? sealed) async {
    final text = await _openText(_attachmentScope(id), sealed);
    if (text == null) return null;
    final value = jsonDecode(text) as Map<String, Object?>;
    return (
      meta: value['meta'] as String?,
      name: value['name'] as String? ?? '',
      mime: value['mime'] as String? ?? '',
      size: (value['size'] as num?)?.toInt() ?? 0,
    );
  }

  Future<ChatMessage> _message(Map<String, Object?> row, int id) async {
    final attachment = await _attachment(id, row['sealed_attachment']);
    final sealedTime = row['sealed_time'];
    final timeMs = sealedTime is Uint8List
        ? int.parse(await _cipher.open(_timeScope(id), sealedTime))
        : row['time_ms'] as int;
    return ChatMessage(
      id: id,
      body:
          await _openText(_bodyScope(id), row['sealed_body']) ??
          row['body'] as String? ??
          '',
      time: DateTime.fromMillisecondsSinceEpoch(timeMs, isUtc: true),
      attachmentMeta: attachment?.meta,
      attachmentPath: row['attachment_path'] as String?,
      attachmentName: attachment?.name,
      attachmentMimeType: attachment?.mime,
      attachmentSize: attachment?.size,
    );
  }

  static DateTime _now() => DateTime.fromMillisecondsSinceEpoch(
    DateTime.now().millisecondsSinceEpoch,
    isUtc: true,
  );

  static String _nonBlank(String text) {
    final cleaned = text.trim();
    if (cleaned.isEmpty) throw ArgumentError('Text is required');
    return cleaned;
  }
}

typedef _Attachment = ({String? meta, String name, String mime, int size});
