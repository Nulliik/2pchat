import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:twopchat_preview/messenger/messenger_hub.dart';
import 'package:twopchat_preview/network/network_settings.dart';
import 'package:twopchat_preview/profile/preview_profile.dart';

Future<void> _eventually(bool Function() check) async {
  final deadline = DateTime.now().add(const Duration(seconds: 10));
  while (!check()) {
    if (DateTime.now().isAfter(deadline)) fail('condition not reached');
    await Future<void>.delayed(const Duration(milliseconds: 50));
  }
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('the internet address is announced only when the user allows '
      'it', (_) async {
    final directory = await Directory.systemTemp.createTemp('2pchat-disc-');
    final profile = _TestProfile(directory);
    var hub = await MessengerHub.open(profile);
    addTearDown(() async {
      await hub.close();
      await directory.delete(recursive: true);
    });
    await hub.saveOwnProfile(hub.ownProfile.copyWith(name: 'Anna'));
    // Only Direct runs here: by default nothing is announced over it.
    expect(hub.network.discoverable, isTrue);
    expect(hub.network.discoverableDirect, isFalse);
    await _eventually(() => hub.directPort != null);
    await hub.setDiscoverable(true);
    expect(hub.discoverableNow, isFalse);

    await hub.setDiscoverableDirect(true);
    await _eventually(() => hub.discoverableNow);
    await hub.setDiscoverableDirect(false);
    await _eventually(() => !hub.discoverableNow);

    // The choice stays.
    await hub.setDiscoverableDirect(true);
    await hub.close();
    final settings = NetworkSettings(profile);
    await settings.load();
    expect(settings.discoverableDirect, isTrue);
    hub = await MessengerHub.open(profile);
    expect(hub.network.discoverableDirect, isTrue);
  }, skip: !Platform.isWindows);
}

class _TestProfile extends PreviewProfile {
  const _TestProfile(this.folder);

  final Directory folder;

  @override
  Future<Directory> directory() async => folder;
}
