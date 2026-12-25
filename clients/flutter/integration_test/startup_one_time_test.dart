import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:twopchat_preview/messenger/messenger_hub.dart';
import 'package:twopchat_preview/profile/preview_profile.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  // The hub repeats the receipt of such a message when it opens, while nobody
  // is connected yet.
  testWidgets('hub opens with an unopened one-time text', (_) async {
    final directory = await Directory.systemTemp.createTemp('2pchat-start-');
    final profile = _TestProfile(directory);
    final peer = base64Encode(List.filled(32, 2));
    var hub = await MessengerHub.open(profile);
    addTearDown(() async {
      await hub.close();
      await directory.delete(recursive: true);
    });
    await hub.saveContact(peer, 'Friend');
    await hub.store.receive(peer, 'e' * 32, 'private', oneTime: true);
    await hub.close();

    hub = await MessengerHub.open(profile);
    expect(await hub.store.unopenedTexts(), hasLength(1));
  });
}

class _TestProfile extends PreviewProfile {
  const _TestProfile(this._directory);

  final Directory _directory;

  @override
  Future<Directory> directory() async => _directory;
}
