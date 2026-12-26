import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:twopchat_preview/messenger/messenger_hub.dart';
import 'package:twopchat_preview/peer/peer_routes.dart';
import 'package:twopchat_preview/profile/preview_profile.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('a local mesh route survives refresh and stops cleanly', (
    tester,
  ) async {
    final folder = await Directory.systemTemp.createTemp('route-lifecycle-');
    final hub = await MessengerHub.open(_Profile(folder));
    addTearDown(() async {
      await hub.close();
      await folder.delete(recursive: true);
    });
    const route = PeerRoute.yggdrasil;
    await hub.network.setPublicPeers(false);
    expect(hub.network.meshPeers, isEmpty);
    final file = File('${folder.path}/engine-routes.json');
    // Withdraw the request while the platform is still preparing the route.
    final starting = hub.startRoute(route);
    await hub.stopRoute(route);
    await starting;
    expect(hub.routeStatus(route), isNull);
    expect(jsonDecode(await file.readAsString()), isEmpty);

    await hub.startRoute(route);
    expect(hub.routeStatus(route)?.ready, isTrue);
    expect(hub.routeStatus(route)?.links, 0);
    expect(jsonDecode(await file.readAsString()), contains(route.name));
    await tester.pump(const Duration(seconds: 4));
    await Future.wait([hub.nudge(), hub.nudge()]);
    await hub.stopRoute(route);
    await tester.pump(const Duration(milliseconds: 1100));
    expect(hub.routeStatus(route), isNull);
    expect(jsonDecode(await file.readAsString()), isEmpty);
    await hub.startRoute(route);
    expect(hub.routeStatus(route)?.ready, isTrue);
    await hub.stopRoute(route);
  }, skip: !Platform.isAndroid);
}

class _Profile extends PreviewProfile {
  const _Profile(this.folder);
  final Directory folder;

  @override
  Future<Directory> directory() async => folder;
}
