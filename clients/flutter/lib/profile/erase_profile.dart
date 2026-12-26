import 'dart:io';

import 'package:flutter/services.dart';
import 'package:path/path.dart' as path;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../peer/history_cipher.dart';
import 'preview_profile.dart';
import 'profile_database.dart';

const _android = MethodChannel('2pchat/engine');

/// Removes the identity, contacts, history and files of [profile]. Nothing of
/// it may be open. The space on the disk is not overwritten; what matters in it
/// was sealed with keys that are gone.
Future<void> eraseProfile(PreviewProfile profile) async {
  if (Platform.isAndroid) {
    // Clears all data, including the Keystore, and ends the process.
    if (await _android.invokeMethod<bool>('erase') != true) {
      throw const FileSystemException('Could not erase the profile');
    }
    return;
  }
  await _clearFolder(profile);
}

/// Makes room for a restored profile and returns the folder for the state of the
/// engine, which must be closed. Unlike [eraseProfile] it leaves the application
/// running.
Future<String> clearProfile(PreviewProfile profile) async {
  final state = Platform.isAndroid
      ? await _android.invokeMethod<String>('forgetIdentity')
      : (await profile.directory()).path;
  if (state == null) {
    throw const FileSystemException('Could not clear the profile');
  }
  await _clearFolder(profile);
  return state;
}

/// Stands in the folder of a profile while it is restored; it is removed last.
const restoreMark = 'restoring';

Future<void> _clearFolder(PreviewProfile profile) async {
  final directory = await profile.directory();
  await _removeClearAttachments(directory);
  final entries = [
    await for (final entry in directory.list(followLinks: false))
      // Named profiles live inside the folder of the unnamed one.
      if (profile.name != null || path.basename(entry.path) != 'profiles')
        entry,
  ];
  // The key first: if anything remains, it is sealed for good.
  entries.sort((a, b) => _rank(a).compareTo(_rank(b)));
  for (final entry in entries) {
    for (var attempt = 1; ; attempt++) {
      try {
        await entry.delete(recursive: true);
        break;
      } on FileSystemException {
        if (!await _exists(entry)) break;
        // A helper process may still be closing its files.
        if (attempt == 20) rethrow;
        await Future<void>.delayed(const Duration(milliseconds: 250));
      }
    }
  }
}

/// Removes the clear copies of local chat attachments that an earlier version
/// kept outside the profile and that were not sealed yet.
Future<void> _removeClearAttachments(Directory profile) async {
  final file = File(path.join(profile.path, 'local_chats.sqlite3'));
  if (!await file.exists()) return;
  Database? database;
  try {
    database = await openForAttachmentCleanup(file, const HistoryCipher());
    final rows = await database.query(
      'message',
      columns: ['attachment_path'],
      where: 'attachment_path IS NOT NULL',
    );
    for (final row in rows) {
      try {
        await File(row['attachment_path'] as String).delete();
      } on FileSystemException {
        // Gone already.
      }
    }
  } catch (_) {
    // The profile goes all the same.
  } finally {
    await database?.close();
  }
}

int _rank(FileSystemEntity entry) => switch (path.basename(entry.path)) {
  'profile-key.dpapi' => 0,
  final name when name.endsWith('.wrapped') || name.endsWith('.pending') => 0,
  restoreMark => 2,
  _ => 1,
};

Future<bool> _exists(FileSystemEntity entry) async =>
    await FileSystemEntity.type(entry.path, followLinks: false) !=
    FileSystemEntityType.notFound;
