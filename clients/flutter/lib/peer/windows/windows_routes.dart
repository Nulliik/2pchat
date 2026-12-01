import 'dart:io';

import 'package:path/path.dart' as path;

import '../../profile/preview_profile.dart';
import '../peer_routes.dart';
import 'windows_mesh_route.dart';
import 'windows_tor_route.dart';

Future<RouteHandle> openWindowsRoute(
  PeerRoute route,
  int port,
  String meshPeer,
  PreviewProfile profile, {
  required Future<void> Function(int pid) superviseTor,
  RouteKeyMaterial? key,
  List<String> bridges = const [],
  String proxy = '',
}) async {
  final bundle = path.dirname(Platform.resolvedExecutable);
  return switch (route) {
    PeerRoute.direct => _DirectRoute(port),
    PeerRoute.yggdrasil => WindowsMeshRoute.open(
      bundle,
      port,
      meshPeer,
      key: key?.key,
      proxy: proxy,
    ),
    PeerRoute.tor => WindowsTorRoute.open(
      bundle,
      (await profile.directory()).path,
      port,
      supervise: superviseTor,
      key: key,
      bridges: bridges,
    ),
  };
}

class _DirectRoute implements RouteHandle {
  _DirectRoute(this._port);

  final int _port;

  @override
  RouteState get state => routeState(ready: true, endpoint: '127.0.0.1:$_port');

  @override
  Future<void> close() async {}
}
