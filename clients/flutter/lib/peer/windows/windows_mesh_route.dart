import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as path;

import '../../network/network_settings.dart';
import '../native_peer_api.dart';
import '../peer_routes.dart';
import 'route_process.dart';

class WindowsMeshRoute implements RouteHandle {
  WindowsMeshRoute._(this._child, this._started, this._lines) {
    unawaited(_child.exitCode.then((_) => _exited = true));
    unawaited(_readLinks().catchError((Object _) {}));
  }

  final Process _child;
  final RouteState _started;
  final StreamIterator<String> _lines;
  bool _exited = false;
  int? _links;

  Future<void> _readLinks() async {
    while (await _lines.moveNext()) {
      if (jsonDecode(_lines.current) case {'links': final int links}) {
        _links = links;
      }
    }
  }

  @override
  RouteState get state => _exited
      ? routeState(failed: true, bootstrapIssue: 'meshProcess')
      : routeState(
          ready: true,
          endpoint: _started.status.endpoint,
          proxy: _started.proxy,
          udpRelay: _started.udpRelay,
          meshPort: _started.status.meshPort,
          links: _links,
        );

  static Future<WindowsMeshRoute> open(
    String bundle,
    int port,
    String peer, {
    String? key,
    String proxy = '',
  }) async {
    final peers = peer.isEmpty ? const <String>[] : peer.split(',');
    if (peers.length > 16 || peers.any((peer) => parseMeshPeer(peer) == null)) {
      throw const PeerFailure('meshPeer');
    }
    final binary = path.join(bundle, '2pchat_mesh.exe');
    final Process child;
    try {
      child = await Process.start(binary, [
        '-port',
        '$port',
        '-peer',
        peer,
        if (proxy.isNotEmpty) ...['-proxy', proxy],
        if (key != null) '-key-stdin',
      ]);
    } on ProcessException {
      throw const PeerFailure('meshProcess');
    }
    unawaited(child.stderr.drain<void>().catchError((Object _) {}));
    final lines = StreamIterator(
      child.stdout.transform(utf8.decoder).transform(const LineSplitter()),
    );
    try {
      if (key != null) {
        // Never on the command line: other processes can read it.
        child.stdin.write('$key\n');
        await child.stdin.flush();
      }
      if (!await lines.moveNext().timeout(const Duration(seconds: 10))) {
        throw const PeerFailure('meshProcess');
      }
      final data = jsonDecode(lines.current) as Map<String, Object?>;
      final endpoint = data['endpoint'] as String;
      final proxy = data['proxy'] as String;
      final udpRelay = data['udpRelay'] as String? ?? '';
      // Both carry the secret of this run: other programs reach loopback too.
      final secretProxy = RegExp(
        r'^2pchat:[0-9a-f]{32}@127\.0\.0\.1:([0-9]{1,5})$',
      );
      final secretRelay = RegExp(r'^[0-9a-f]{32}@127\.0\.0\.1:([0-9]{1,5})$');
      final match = RegExp(r'^\[([0-9a-fA-F:]+)\]:([0-9]+)$')
          .firstMatch(endpoint);
      final address = match == null
          ? null
          : InternetAddress.tryParse(match[1]!);
      if (address == null ||
          address.type != InternetAddressType.IPv6 ||
          address.rawAddress.first & 0xfe != 2 ||
          match![2] != '$port' ||
          !secretProxy.hasMatch(proxy) ||
          (udpRelay.isNotEmpty && !secretRelay.hasMatch(udpRelay))) {
        throw const PeerFailure('meshProcess');
      }
      return WindowsMeshRoute._(
        child,
        routeState(
          ready: true,
          endpoint: endpoint,
          proxy: proxy,
          udpRelay: udpRelay,
        ),
        lines,
      );
    } catch (_) {
      await lines.cancel();
      child.kill();
      await stopRouteProcess(child);
      throw const PeerFailure('meshProcess');
    }
  }

  @override
  Future<void> close() async {
    try {
      await _child.stdin.close();
    } finally {
      await stopRouteProcess(_child);
    }
  }
}
