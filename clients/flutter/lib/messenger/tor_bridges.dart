import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as path;

import '../profile/preview_profile.dart';

/// How Tor reaches its network. Bridges help where relays are blocked.
/// [auto] gives Tor all built-in bridges, which uses those that answer.
enum TorBridgeMode { none, auto, obfs4, snowflake, custom }

typedef TorBridgeSettings = ({TorBridgeMode mode, List<String> custom});

const noTorBridges = (mode: TorBridgeMode.none, custom: <String>[]);

/// Tor Browser's public bridges (pt_config.json of the 16.0.3 expert bundle).
const _obfs4 = [
  'obfs4 37.218.245.14:38224 D9A82D2F9C2F65A18407B1D2B764F130847F8B5D cert=bjRaMrr1BRiAW8IE9U5z27fQaYgOhX1UCmOpg2pFpoMvo6ZgQMzLsaTzzQNTlm7hNcb+Sg iat-mode=0',
  'obfs4 209.148.46.65:443 74FAD13168806246602538555B5521A0383A1875 cert=ssH+9rP8dG2NLDN2XuFw63hIO/9MNNinLmxQDpVa+7kTOa9/m+tGWT1SmSYpQ9uTBGa6Hw iat-mode=0',
  'obfs4 146.57.248.225:22 10A6CD36A537FCE513A322361547444B393989F0 cert=K1gDtDAIcUfeLqbstggjIw2rtgIKqdIhUlHp82XRqNSq/mtAjp1BIC9vHKJ2FAEpGssTPw iat-mode=0',
  'obfs4 45.145.95.6:27015 C5B7CD6946FF10C5B3E89691A7D3F2C122D2117C cert=TD7PbUO0/0k6xYHMPW3vJxICfkMZNdkRrb63Zhl5j9dW3iRGiCx0A7mPhe5T2EDzQ35+Zw iat-mode=0',
  'obfs4 51.222.13.177:80 5EDAC3B810E12B01F6FD8050D2FD3E277B289A08 cert=2uplIpLQ0q9+0qMFrK5pkaYRDOe460LL9WHBvatgkuRr/SL31wBOEupaMMJ6koRE6Ld0ew iat-mode=0',
  'obfs4 212.83.43.95:443 BFE712113A72899AD685764B211FACD30FF52C31 cert=ayq0XzCwhpdysn5o0EyDUbmSOx3X/oTEbzDMvczHOdBJKlvIdHHLJGkZARtT4dcBFArPPg iat-mode=1',
  'obfs4 212.83.43.74:443 39562501228A4D5E27FCA4C0C81A01EE23AE3EE4 cert=PBwr+S8JTVZo6MPdHnkTwXJPILWADLqfMGoVvhZClMq/Urndyd42BwX9YFJHZnBB3H0XCw iat-mode=1',
];

const _snowflakeConfig =
    'url=https://1098762253.rsc.cdn77.org/ '
    'fronts=app.datapacket.com,www.datapacket.com '
    'ice=stun:stun.epygi.com:3478,stun:stun.uls.co.za:3478,'
    'stun:stun.voipgate.com:3478,stun:stun.mixvoip.com:3478,'
    'stun:stun.telnyx.com:3478,stun:stun.hot-chilli.net:3478,'
    'stun:stun.fitauto.ru:3478,stun:stun.m-online.net:3478 '
    'utls-imitate=hellorandomizedalpn';

const _snowflake = [
  'snowflake 192.0.2.3:80 2B280B23E1107BB62ABFC40DDCC8824814F80A72 fingerprint=2B280B23E1107BB62ABFC40DDCC8824814F80A72 $_snowflakeConfig',
  'snowflake 192.0.2.4:80 8838024498816A039FCBBAB14E6F40A0843051FA fingerprint=8838024498816A039FCBBAB14E6F40A0843051FA $_snowflakeConfig',
];

const maxTorBridges = 20;
const torTransports = ['obfs4', 'snowflake', 'webtunnel'];

final _fingerprint = RegExp(r'^[0-9A-Fa-f]{40}$');
final _host = RegExp(r'^[A-Za-z0-9.-]{1,253}$');
final _ipv6 = RegExp(r'^\[[0-9A-Fa-f:.]{2,45}\]$');
// Printable ASCII without quotes, backslashes and comments: each line goes
// into Tor's configuration.
final _safe = RegExp(r'^[!$-\[\]-~ ]*$');

/// Normalizes pasted bridge lines. Throws [FormatException] if any is not a
/// supported bridge, so nothing else can reach Tor's configuration. Its offset
/// is the number of the wrong line, counted from 1 with empty ones.
List<String> parseTorBridges(String text) {
  if (text.length > 16384) throw const FormatException('size');
  final bridges = <String>[];
  for (final (i, line) in const LineSplitter().convert(text).indexed) {
    if (line.trim().isEmpty) continue;
    if (bridges.length == maxTorBridges) throw const FormatException('count');
    try {
      bridges.add(_parseLine(line.trim()));
    } on FormatException catch (error) {
      throw FormatException(error.message, null, i + 1);
    }
  }
  return bridges;
}

String _parseLine(String line) {
  if (line.length > 2048 || line.contains('#') || !_safe.hasMatch(line)) {
    throw const FormatException('characters');
  }
  final parts = line.split(RegExp(' +'));
  if (parts.first.toLowerCase() == 'bridge') parts.removeAt(0);
  if (parts.length < 3) throw const FormatException('parts');
  final transport = parts[0].toLowerCase();
  final separator = parts[1].lastIndexOf(':');
  final host = separator < 1 ? '' : parts[1].substring(0, separator);
  final port = separator < 1
      ? null
      : int.tryParse(parts[1].substring(separator + 1));
  if (!torTransports.contains(transport) ||
      !(_host.hasMatch(host) || _ipv6.hasMatch(host)) ||
      port == null ||
      port < 1 ||
      port > 65535 ||
      !_fingerprint.hasMatch(parts[2])) {
    throw const FormatException('bridge');
  }
  final options = <String, String>{};
  for (final part in parts.skip(3)) {
    final equals = part.indexOf('=');
    if (equals < 1 || equals == part.length - 1) {
      throw const FormatException('option');
    }
    options[part.substring(0, equals).toLowerCase()] = part.substring(
      equals + 1,
    );
  }
  bool https(String? url) => url != null && url.startsWith('https://');
  final complete = switch (transport) {
    'obfs4' => options['cert'] != null,
    'snowflake' =>
      https(options['url']) &&
          (options['fronts'] ?? options['front']) != null &&
          options['ice'] != null,
    _ => https(options['url']),
  };
  if (!complete) throw const FormatException('option');
  return [transport, ...parts.skip(1)].join(' ');
}

/// The lines for Tor's configuration.
List<String> torBridgeLines(TorBridgeSettings settings) =>
    switch (settings.mode) {
      TorBridgeMode.none => const [],
      TorBridgeMode.auto => const [..._obfs4, ..._snowflake],
      TorBridgeMode.obfs4 => _obfs4,
      TorBridgeMode.snowflake => _snowflake,
      TorBridgeMode.custom when settings.custom.isNotEmpty => settings.custom,
      // Never without the bridges the user asked for.
      TorBridgeMode.custom => throw const FormatException('bridges'),
    };

/// The torrc part for [bridges]; [plugin] is the Lyrebird executable.
List<String> torBridgeConfig(List<String> bridges, String plugin) => [
  if (bridges.isNotEmpty) ...[
    'UseBridges 1',
    'ClientTransportPlugin ${{for (final line in bridges) line.split(' ').first}.join(',')} exec $plugin',
    for (final line in bridges) 'Bridge $line',
  ],
];

class TorBridgeStore {
  const TorBridgeStore(this._profile);

  final PreviewProfile _profile;

  /// Throws [FormatException] for damaged settings instead of connecting
  /// without bridges.
  Future<TorBridgeSettings> load() async {
    final file = await _file();
    if (!await file.exists()) return noTorBridges;
    try {
      final data = jsonDecode(await file.readAsString()) as Map;
      return (
        mode: TorBridgeMode.values.byName(data['mode'] as String),
        // Checked again, one by one: the file could have been changed.
        custom: [
          for (final line in (data['custom'] as List).cast<String>())
            _parseLine(line),
        ],
      );
    } catch (_) {
      throw const FormatException('bridges');
    }
  }

  Future<void> save(TorBridgeSettings settings) async {
    final file = await _file();
    final tmp = File('${file.path}.tmp');
    await tmp.writeAsString(
      jsonEncode({'mode': settings.mode.name, 'custom': settings.custom}),
      flush: true,
    );
    await tmp.rename(file.path);
  }

  Future<File> _file() async =>
      File(path.join((await _profile.directory()).path, 'tor-bridges.json'));
}
