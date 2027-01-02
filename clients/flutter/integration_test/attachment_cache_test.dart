import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path_provider/path_provider.dart';
import 'package:twopchat_preview/messenger/file_transfer_files.dart';
import 'package:twopchat_preview/messenger/messenger_hub.dart';
import 'package:twopchat_preview/profile/preview_profile.dart';

import 'sample_media.dart';

class _Profile extends PreviewProfile {
  const _Profile(this.root);
  final Directory root;
  @override
  Future<Directory> directory() async => root;
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'a picked video is cleaned before sealing, without rewriting the original',
    (_) async {
      final root = await (await getTemporaryDirectory()).createTemp(
        'video-test-',
      );
      final profile = await root.createTemp('profile-');
      final hub = await MessengerHub.open(_Profile(profile));
      addTearDown(() async {
        await hub.close();
        await root.delete(recursive: true);
      });
      final marker = ascii.encode('PRIVATE-GPS-TEST');
      final input = [
        ...base64Decode(sampleVideo),
        0,
        0,
        0,
        8 + marker.length,
        ...ascii.encode('free'),
        ...marker,
      ];
      final source = await File('${root.path}/movie.mp4').writeAsBytes(input);
      final meta = await hub.engine.prepareFile(
        source.path,
        'movie.mp4',
        'a' * 32,
      );
      final sent = await hub.engine.readFile(
        hub.fingerprint,
        meta,
        outgoing: true,
      );
      expect(sent.length, input.length);
      expect(latin1.decode(sent), isNot(contains('PRIVATE-GPS-TEST')));
      expect(await source.readAsBytes(), input);
      final poster = await hub.posters.of(
        hub.fingerprint,
        meta,
        outgoing: true,
      );
      expect((poster!.image.width, poster.image.height), (64, 96));
      await for (final entry in profile.list(
        recursive: true,
        followLinks: false,
      )) {
        if (entry is File) {
          final contents = latin1.decode(await entry.readAsBytes());
          expect(contents, isNot(contains('PRIVATE-GPS-TEST')));
          expect(contents, isNot(contains('ftypisom')));
        }
      }
    },
  );

  testWidgets('a failed export leaves no clear copy or partial file', (
    _,
  ) async {
    late Directory exportDir;
    await expectLater(
      saveStoredFile('movie.mp4', (path) async {
        final file = File(path);
        exportDir = file.parent;
        await file.writeAsString('private');
        await File('${exportDir.path}/.2pchat-123').writeAsString('partial');
        throw const FileSystemException('interrupted');
      }),
      throwsA(isA<FileSystemException>()),
    );
    expect(await exportDir.exists(), isFalse);
  });

  testWidgets('a private cache sweep preserves unrelated files', (_) async {
    final root = await (await getTemporaryDirectory()).createTemp(
      'privacy-test-',
    );
    addTearDown(() => root.delete(recursive: true));
    final folder = await root.createTemp('2pchat-export-');
    await File('${folder.path}/file').writeAsString('private');
    final original = await File('${root.path}/movie.mp4')
        .writeAsString('video');
    await cleanAttachmentCache(root, privateCache: true);
    expect(await folder.exists(), isFalse);
    expect(await original.readAsString(), 'video');
  });
}
