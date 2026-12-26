import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path/path.dart' as path;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:twopchat_preview/chat/chat_view_model.dart';
import 'package:twopchat_preview/chat/local_files.dart';
import 'package:twopchat_preview/chat/sqlite_chat_store.dart';
import 'package:twopchat_preview/messenger/messenger_hub.dart';
import 'package:twopchat_preview/peer/history_cipher.dart';
import 'package:twopchat_preview/profile/erase_profile.dart';
import 'package:twopchat_preview/profile/preview_profile.dart';
import 'package:twopchat_preview/profile/profile_database.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('local chats and their attachments are sealed in the profile', (
    _,
  ) async {
    final directory = await Directory.systemTemp.createTemp('2pchat-local-');
    final outside = await Directory.systemTemp.createTemp('2pchat-outside-');
    final profile = _TestProfile(directory);
    final hub = await MessengerHub.open(profile);
    final databasePath = path.join(directory.path, 'local_chats.sqlite3');
    var hubOpen = true;
    addTearDown(() async {
      if (hubOpen) await hub.close();
      if (await directory.exists()) await directory.delete(recursive: true);
      await outside.delete(recursive: true);
    });
    final files = EngineLocalFiles(hub.engine);

    // An earlier version's chat, with a clear copy outside the profile.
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
    final clear = File(path.join(outside.path, '1-old.txt'));
    await clear.writeAsString('an old clear note');
    await old.insert('conversation', {'id': 1, 'title': null});
    await old.insert('message', {
      'conversation_id': 1,
      'body': 'kept for later',
      'time_ms': 1,
      'attachment_path': clear.path,
      'attachment_name': 'old.txt',
      'attachment_mime': 'application/octet-stream',
      'attachment_size': 17,
    });
    await old.close();

    final store = await SqliteChatStore.open(databasePath);
    final model = ChatViewModel(store);
    await model.loadConversations();
    await model.sealLegacyAttachments(files);
    expect(await clear.exists(), isFalse, reason: 'the clear copy remains');
    final moved = model.messages.single;
    expect(moved.attachmentPath, isNull);
    expect(
      utf8.decode(await files.read(moved.attachmentMeta!)),
      'an old clear note',
    );

    // A new attachment is sealed by the engine, not copied.
    final source = File(path.join(outside.path, 'photo.bin'));
    await source.writeAsBytes(utf8.encode('a secret picture'));
    final meta = await files.sealFile(source.path, 'photo.bin');
    await model.saveAttachment(
      1,
      body: 'my note',
      attachmentMeta: meta,
      attachmentName: 'photo.bin',
      attachmentMimeType: 'application/octet-stream',
      attachmentSize: 16,
    );
    expect(
      utf8.decode(await files.read(model.messages.first.attachmentMeta!)),
      'a secret picture',
    );
    await store.close();
    model.dispose();

    // Nothing of it is in the clear inside the profile.
    await for (final entry in directory.list(recursive: true)) {
      if (entry is! File) continue;
      final List<int> bytes;
      try {
        bytes = await entry.readAsBytes();
      } on FileSystemException {
        continue; // A lock file the engine holds.
      }
      final text = latin1.decode(bytes, allowInvalid: true);
      for (final secret in [
        'a secret picture',
        'an old clear note',
        'my note',
        'kept for later',
      ]) {
        expect(
          text.contains(secret),
          isFalse,
          reason: '${entry.path}: $secret',
        );
      }
    }

    // Erasing the profile removes it all, also a clear copy still named.
    final reopened = await openProfileDatabase(
      databasePath,
      const HistoryCipher(),
    );
    final leftover = File(path.join(outside.path, '2-left.txt'));
    await leftover.writeAsString('not sealed yet');
    await reopened.update(
      'message',
      {'attachment_path': leftover.path},
      where: 'id = ?',
      whereArgs: [moved.id],
    );
    await reopened.close();
    await hub.close();
    hubOpen = false;
    await eraseProfile(profile);
    expect(await leftover.exists(), isFalse);
    expect(await File(databasePath).exists(), isFalse);
  }, skip: !Platform.isWindows);
}

class _TestProfile extends PreviewProfile {
  const _TestProfile(this.folder);

  final Directory folder;

  @override
  Future<Directory> directory() async => folder;
}
