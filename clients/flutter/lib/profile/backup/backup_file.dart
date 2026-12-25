import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as path;

import '../../chat/sqlite_chat_store.dart';
import '../../engine/engine_native.dart';
import '../../messenger/file_transfer_files.dart';
import '../../messenger/messenger_hub.dart';
import '../../peer/history_cipher.dart';
import '../erase_profile.dart';
import '../preview_profile.dart';
import 'profile_backup.dart';

const _android = MethodChannel('2pchat/engine');

const minBackupPassword = 8;

/// Writes the profile to a new file at [target]. The application may go on. Returns
/// how many messages could not be read and are left out.
Future<int> createBackup(
  MessengerHub hub,
  SqliteChatStore localChats,
  String target,
  String password, {
  void Function(int count)? onMessages,
}) async {
  var unread = 0;
  await hub.engine.startBackup(target, password, (commands) async {
    unread = await writeProfile(
      await hub.profile.directory(),
      _EngineSink(commands),
      owner: hub.fingerprint,
      history: hub.store.database,
      localChats: localChats.database,
      onMessages: onMessages,
    );
  });
  return unread;
}

class _EngineSink implements BackupSink {
  const _EngineSink(this._commands);
  final EngineCommands _commands;

  @override
  Future<void> begin(String name) =>
      _commands.call({'command': 'backupBegin', 'name': name});

  @override
  Future<void> add(Uint8List data) =>
      _commands.call({'command': 'backupData', 'data': data});
}

/// A backup that the password opened.
class OpenBackup {
  OpenBackup._(this._commands, this._file, this.fingerprint);

  /// Whether it came straight from the old device, which is switched off.
  bool moved = false;

  final EngineCommands _commands;
  final ChosenFile _file;

  /// Of the profile inside.
  final String fingerprint;

  static Future<OpenBackup> open(ChosenFile file, String password) async {
    final commands = await EngineCommands.start();
    try {
      final reply = await commands.call({
        'command': 'restoreOpen',
        'path': file.path,
        'text': password,
      });
      return OpenBackup._(commands, file, reply['fingerprint'] as String);
    } catch (_) {
      commands.stop();
      rethrow;
    }
  }

  /// Puts it in place of [profile], of which nothing may be open and nothing is
  /// kept. If it fails, there is no profile.
  Future<void> restore(
    PreviewProfile profile, {
    @visibleForTesting HistoryCipher cipher = const HistoryCipher(),
    void Function(int count)? onMessages,
  }) async {
    final folder = await profile.directory();
    final state = await clearProfile(profile);
    final mark = File(path.join(folder.path, restoreMark));
    await mark.writeAsString('', flush: true);
    try {
      await readProfile(
        folder,
        _EngineSource(_commands, state),
        owner: fingerprint,
        cipher: cipher,
        onMessages: onMessages,
      );
      // The identity comes last: without it the rest is not a profile.
      await _commands.call({
        'command': 'restoreDone',
        'path': state,
        if (Platform.isWindows) 'profile': folder.path,
      });
      if (Platform.isAndroid) {
        await _android.invokeMethod<void>('restoreIdentity');
      }
      await mark.delete();
    } catch (_) {
      await clearProfile(profile);
      rethrow;
    }
  }

  Future<void> close() async {
    try {
      await _commands.call({'command': 'restoreClose'});
    } catch (_) {
      // The next one closes it.
    }
    _commands.stop();
    await _file.discard();
  }
}

Future<File> _moveMark(PreviewProfile profile) async =>
    File(path.join((await profile.directory()).path, 'moved'));

/// Whether the profile went to another device and must not be used here.
Future<bool> isMoved(PreviewProfile profile) async =>
    (await _moveMark(profile)).exists();

Future<void> setMoved(PreviewProfile profile, bool moved) async {
  final mark = await _moveMark(profile);
  if (moved) {
    await mark.writeAsString('', flush: true);
  } else if (await mark.exists()) {
    await mark.delete();
  }
}

/// Clears what is left if the application ended while a profile was restored.
Future<void> clearUnfinishedRestore(PreviewProfile profile) async {
  final folder = await profile.directory();
  if (await File(path.join(folder.path, restoreMark)).exists()) {
    await clearProfile(profile);
  }
}

class _EngineSource implements BackupSource {
  _EngineSource(this._commands, this._state);
  final EngineCommands _commands;
  final String _state;
  bool _more = false;

  @override
  Future<String?> next() async {
    final reply = await _commands.call({'command': 'restoreNext'});
    _more = reply['more'] == true;
    return _more ? reply['meta'] as String : null;
  }

  @override
  Future<Uint8List?> read() async {
    if (!_more) return null;
    final reply = await _commands.call({'command': 'restoreRead'});
    _more = reply['more'] == true;
    return reply['data'] == null ? null : engineBytes(reply['data']);
  }

  @override
  Future<void> keep(String name) =>
      _commands.call({'command': 'restoreState', 'name': name, 'path': _state});
}
