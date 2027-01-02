import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:twopchat_preview/messenger/file_transfer_files.dart';

void main() {
  late Directory cache;
  setUp(() async => cache = await Directory.systemTemp.createTemp('2pc-test-'));
  tearDown(() => cache.delete(recursive: true));

  Future<File> copy(String name) async {
    final file = File('${cache.path}/$name');
    await file.parent.create(recursive: true);
    return file.writeAsString('private');
  }

  test(
    'private startup sweep removes abandoned picker and export copies only',
    () async {
      final picked = await copy(
        'outgoing/aaaa0000-0000-0000-0000-000000000000',
      );
      final clear = await copy('2pchat-export-abcdef/file');
      final interrupted = await copy('2pchat-export-abcdef/.2pchat-123');
      final other = await copy('2pchat-export-other/user.txt');
      final original = await copy('outgoing/video.mp4');
      await cleanAttachmentCache(cache, privateCache: true);
      for (final file in [picked, clear, interrupted]) {
        expect(await file.exists(), isFalse);
      }
      expect(await clear.parent.exists(), isFalse);
      for (final file in [original, other]) {
        expect(await file.readAsString(), 'private');
      }
    },
  );

  test('fresh exports of other desktop profiles are preserved', () async {
    final active = await copy('2pchat-export-abc123/file');
    await cleanAttachmentCache(cache, privateCache: false);
    expect(await active.exists(), isTrue);
  });

  test('the sweep never follows links to another folder', () async {
    final outside = await copy('documents/file');
    await Link('${cache.path}/2pchat-export-link').create(outside.parent.path);
    await cleanAttachmentCache(cache, privateCache: true);
    expect(await outside.readAsString(), 'private');
  }, skip: Platform.isWindows);
}
