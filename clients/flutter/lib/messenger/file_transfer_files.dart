import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as path;
import 'package:path_provider/path_provider.dart';

import '../peer/native_peer_api.dart';

const maxFileBytes = 100 * 1024 * 1024;
const _android = MethodChannel('2pchat/preview_attachment_files');

/// A file to send. [discard] removes it if it is a private copy.
class ChosenFile {
  const ChosenFile(this.path, this.name, {required this.temporary});

  final String path;
  final String name;
  final bool temporary;

  Future<void> discard() async {
    if (temporary) await _remove(File(path));
  }
}

/// Stands in for the system's picture chooser in tests.
@visibleForTesting
Future<ChosenFile?> Function()? debugChooseProfileImage;

Future<ChosenFile?> chooseProfileImage() async {
  if (debugChooseProfileImage case final choose?) return choose();
  if (Platform.isAndroid) {
    try {
      final file = await _android.invokeMapMethod<String, Object?>(
        'chooseImage',
      );
      if (file == null) return null;
      return ChosenFile(
        file['path'] as String,
        file['name'] as String,
        temporary: true,
      );
    } on PlatformException catch (error) {
      throw PeerFailure(error.code);
    }
  }
  final file = await FilePicker.pickFile(type: FileType.image);
  if (file == null) return null;
  final source = file.path;
  final size = await file.length();
  if (source == null || size == null || size < 1 || size > maxFileBytes) {
    throw const PeerFailure('attachmentSize');
  }
  return ChosenFile(source, file.name, temporary: false);
}

Future<ChosenFile?> chooseFile() async {
  if (Platform.isAndroid) {
    try {
      final file = await _android.invokeMapMethod<String, Object?>(
        'chooseFile',
      );
      if (file == null) return null;
      return ChosenFile(
        file['path'] as String,
        file['name'] as String,
        temporary: true,
      );
    } on PlatformException catch (error) {
      throw PeerFailure(error.code);
    }
  }
  final file = await FilePicker.pickFile();
  if (file == null) return null;
  final size = await file.length();
  final source = file.path;
  if (size == null || size < 1 || size > maxFileBytes || source == null) {
    throw const PeerFailure('attachmentSize');
  }
  return ChosenFile(source, file.name, temporary: false);
}

/// A backup of a profile, of any size.
Future<ChosenFile?> chooseBackup() async {
  if (Platform.isAndroid) {
    try {
      final file = await _android.invokeMapMethod<String, Object?>(
        'chooseBackup',
      );
      if (file == null) return null;
      return ChosenFile(
        file['path'] as String,
        file['name'] as String,
        temporary: true,
      );
    } on PlatformException catch (error) {
      throw PeerFailure(error.code);
    }
  }
  final file = await FilePicker.pickFile();
  final source = file?.path;
  return source == null
      ? null
      : ChosenFile(source, file!.name, temporary: false);
}

/// Several files to send; empty if cancelled.
/// Stands in for the system's file chooser in tests.
@visibleForTesting
Future<List<ChosenFile>> Function(String mimeType)? debugChooseFiles;

Future<List<ChosenFile>> chooseFiles({String mimeType = '*/*'}) async {
  if (debugChooseFiles case final choose?) return choose(mimeType);
  if (Platform.isAndroid) {
    try {
      final method = mimeType == 'sticker-source'
          ? 'chooseStickerSources'
          : mimeType == 'gif-source'
          ? 'chooseGifSources'
          : mimeType == 'image/*' ||
                mimeType == 'video/*' ||
                mimeType == 'image/gif'
          ? 'chooseMedia'
          : 'chooseFiles';
      final files = await _android.invokeListMethod<Object?>(method, {
        'mimeType': mimeType,
      });
      return [
        for (final file in (files ?? const []).cast<Map<Object?, Object?>>())
          ChosenFile(
            file['path'] as String,
            file['name'] as String,
            temporary: true,
          ),
      ];
    } on PlatformException catch (error) {
      throw PeerFailure(error.code);
    }
  }
  const stickerExtensions = [
    'jpg',
    'jpeg',
    'png',
    'webp',
    'bmp',
    'gif',
    'mp4',
    'm4v',
    'mov',
    'webm',
    '3gp',
    'mkv',
    'avi',
  ];
  final chosen = <ChosenFile>[];
  final result = await FilePicker.pickFiles(
    type: switch (mimeType) {
      'image/*' => FileType.image,
      'video/*' => FileType.video,
      'image/gif' || 'sticker-source' || 'gif-source' => FileType.custom,
      _ => FileType.any,
    },
    allowedExtensions: switch (mimeType) {
      'image/gif' => const ['gif'],
      'sticker-source' => stickerExtensions,
      'gif-source' => const ['gif'],
      _ => null,
    },
  );
  for (final file in result.take(30)) {
    final size = await file.length();
    final source = file.path;
    if (size == null || size < 1 || size > maxFileBytes || source == null) {
      throw const PeerFailure('attachmentSize');
    }
    chosen.add(ChosenFile(source, file.name, temporary: false));
  }
  return chosen;
}

/// Exports a stored file through [export] and saves it where the user chooses.
/// The clear copy exists only while the dialog is open.
Future<void> saveTextFile(String name, String contents) async {
  final cache = await getTemporaryDirectory();
  final folder = await cache.createTemp('2pchat-export-');
  final clear = File(path.join(folder.path, 'file'));
  try {
    await clear.writeAsString(contents, flush: true);
    if (Platform.isAndroid) {
      await _android.invokeMethod<bool>('saveFile', {
        'path': clear.path,
        'name': name,
      });
      return;
    }
    final target = await FilePicker.saveFile(
      fileName: name,
      bytes: Uint8List.fromList(await clear.readAsBytes()),
    );
    if (target != null) await clear.copy(target.toFilePath());
  } on PlatformException catch (error) {
    throw PeerFailure(error.code);
  } finally {
    await _remove(clear);
    try {
      await folder.delete(recursive: true);
    } on FileSystemException {
      // The system clears its temporary folder.
    }
  }
}

/// Whether it was saved is known on Android and on Windows alike.
Future<bool> saveStoredFile(
  String name,
  Future<void> Function(String path) export,
) async {
  final cache = await getTemporaryDirectory();
  final folder = await cache.createTemp('2pchat-export-');
  final clear = File(path.join(folder.path, 'file'));
  try {
    await export(clear.path);
    if (Platform.isAndroid) {
      return await _android.invokeMethod<bool>('saveFile', {
            'path': clear.path,
            'name': name,
          }) ==
          true;
    }
    // The dialog needs content: the checked file replaces this placeholder.
    final target = await FilePicker.saveFile(
      fileName: name,
      bytes: Uint8List(1),
    );
    if (target == null) return false;
    await clear.copy(target.toFilePath());
    return true;
  } on PlatformException catch (error) {
    throw PeerFailure(error.code);
  } finally {
    await _remove(clear);
    try {
      await folder.delete(recursive: true);
    } on FileSystemException {
      // The system clears its temporary folder.
    }
  }
}

/// Android has a private cache and runs this before any file picker opens.
/// Desktop profiles share a temp directory, so recent exports can still be active.
Future<void> removeOldCopies() async {
  try {
    await cleanAttachmentCache(
      await getTemporaryDirectory(),
      privateCache: Platform.isAndroid,
    );
  } catch (_) {
    // A missing cache must not prevent startup.
  }
}

final _outgoingName = RegExp(r'^[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}$');
final _exportName = RegExp(r'^2pchat-export-[A-Za-z0-9_-]+$');
final _unfinishedExport = RegExp(r'^\.2pchat-[0-9]+$');

@visibleForTesting
Future<void> cleanAttachmentCache(
  Directory cache, {
  required bool privateCache,
}) async {
  final limit = DateTime.now().subtract(const Duration(hours: 1));
  await for (final entry in cache.list(followLinks: false)) {
    if (entry is! Directory) continue;
    final name = path.basename(entry.path);
    final outgoing = privateCache && name == 'outgoing';
    if (!outgoing && !_exportName.hasMatch(name)) continue;
    try {
      if (!privateCache && !(await entry.stat()).modified.isBefore(limit)) {
        continue;
      }
      await for (final file in entry.list(followLinks: false)) {
        if (file is! File) continue;
        final base = path.basename(file.path);
        final owned = outgoing
            ? _outgoingName.hasMatch(base)
            : base == 'file' ||
                  base == '2pchat-network-log.txt' ||
                  _unfinishedExport.hasMatch(base);
        if (owned &&
            (privateCache || (await file.stat()).modified.isBefore(limit))) {
          await _remove(file);
        }
      }
      // Never recursively delete an unfamiliar file or follow a symlink.
      if (!outgoing) await entry.delete();
    } on FileSystemException {
      // Continue with other copies even if one folder is still in use.
    }
  }
}

Future<void> _remove(File file) async {
  try {
    if (await file.exists()) await file.delete();
  } on FileSystemException {
    // The system clears its temporary folder.
  }
}
