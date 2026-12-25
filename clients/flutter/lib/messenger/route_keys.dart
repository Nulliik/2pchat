import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as path;

import '../peer/history_cipher.dart';
import '../peer/native_peer_api.dart';
import '../peer/peer_routes.dart';
import '../profile/preview_profile.dart';

/// Long-lived overlay keys, so the Yggdrasil and onion addresses that contacts
/// saved stay valid across restarts. The stored seed is sealed with DPAPI or
/// Android Keystore and is independent of the identity key.
class RouteKeys {
  const RouteKeys(this._profile, this._derive);

  final PreviewProfile _profile;
  final Future<RouteKeyMaterial> Function(PeerRoute route, String? seed) _derive;
  static const _cipher = HistoryCipher();

  /// The key of [route], created on first use. An unreadable stored key fails
  /// instead of silently giving the contact a different address.
  Future<RouteKeyMaterial> load(PeerRoute route) async {
    final file = await _file(route);
    if (await file.exists()) {
      try {
        if (await file.length() > 4096) throw const FormatException('size');
        final seed = await _cipher.open(
          _scope(route),
          Uint8List.fromList(await file.readAsBytes()),
        );
        return await _derive(route, seed);
      } catch (_) {
        throw const PeerFailure('routeKey');
      }
    }
    final key = await _derive(route, null);
    final sealed = await _cipher.seal(_scope(route), key.seed, create: true);
    final tmp = File('${file.path}.tmp');
    await tmp.writeAsBytes(sealed, flush: true);
    await tmp.rename(file.path);
    return key;
  }

  /// The next [load] creates a new key and address.
  Future<void> forget(PeerRoute route) async {
    final file = await _file(route);
    if (await file.exists()) await file.delete();
  }

  static String _scope(PeerRoute route) => 'route-key/${route.name}';

  Future<File> _file(PeerRoute route) async =>
      File(path.join((await _profile.directory()).path, 'route-key-${route.name}'));
}
