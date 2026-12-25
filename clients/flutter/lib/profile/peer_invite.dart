import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';

import '../peer/peer_routes.dart';

const maxPeerInviteLength = 1024;

/// An invitation has a [name] to search the device by, or an [address] to dial,
/// or neither when only the fingerprint is known.
typedef PeerInvite = ({
  String fingerprint,
  String? name,
  PeerInviteAddress? address,
});

final _control = RegExp(r'[\x00-\x1f\x7f]');

final _fingerprint = RegExp(r'^[A-Za-z0-9+/]{43}=$');
final _meshEndpoint = RegExp(
  r'^\[(?<host>[0-9a-fA-F:]+)\]:(?<port>[1-9][0-9]{0,4})$',
);
// The last Base32 symbol is the five low bits of the Tor v3 version byte.
final _onionEndpoint = RegExp(
  r'^[a-z2-7]{55}d\.onion:(?<port>[1-9][0-9]{0,4})$',
);

final class PeerInviteAddress {
  const PeerInviteAddress._(this.route, this.endpoint);

  final PeerRoute route;
  final String endpoint;

  static PeerInviteAddress? parse(PeerRoute route, String endpoint) {
    if (endpoint.length > 68) return null;
    final pattern = switch (route) {
      PeerRoute.direct => null,
      PeerRoute.yggdrasil => _meshEndpoint,
      PeerRoute.tor => _onionEndpoint,
    };
    final match = pattern?.firstMatch(endpoint);
    if (match == null || match.end != endpoint.length) return null;
    if (int.parse(match.namedGroup('port')!) > 65535) return null;
    if (route == PeerRoute.yggdrasil) {
      final ip = InternetAddress.tryParse(match.namedGroup('host')!);
      if (ip == null ||
          ip.type != InternetAddressType.IPv6 ||
          (ip.rawAddress.first & 0xfe) != 0x02) {
        return null;
      }
    }
    return PeerInviteAddress._(route, endpoint);
  }
}

bool isPeerFingerprint(String value) {
  if (value.length != 44 || !_fingerprint.hasMatch(value)) return false;
  try {
    return base64Encode(base64Decode(value)) == value;
  } on FormatException {
    return false;
  }
}

/// The whole code of the search address of [fingerprint], without dashes.
String peerSearchCode(String fingerprint) =>
    sha256.convert(utf8.encode(fingerprint)).toString().substring(0, 20);

/// The link with which a friend can add this device without knowing where it
/// is: they look for it under [name], as with a search address.
String peerNameInviteLink(String fingerprint, String name) => Uri(
  scheme: 'twopchat',
  host: 'invite',
  path: '/v3',
  queryParameters: {'key': fingerprint, 'name': name.trim()},
).toString();

String peerInviteLink(String fingerprint, {PeerInviteAddress? address}) => Uri(
  scheme: 'twopchat',
  host: 'invite',
  path: address == null ? '/v1' : '/v2',
  queryParameters: {
    'key': fingerprint,
    if (address != null) 'route': address.route.name,
    if (address != null) 'addr': address.endpoint,
  },
).toString();

PeerInvite? parsePeerInvite(String input) {
  if (input.length > maxPeerInviteLength) return null;
  final value = input.trim();
  if (isPeerFingerprint(value)) {
    return (fingerprint: value, name: null, address: null);
  }
  try {
    final uri = Uri.parse(value);
    if (uri.scheme != 'twopchat' ||
        uri.host != 'invite' ||
        uri.hasFragment ||
        uri.hasPort ||
        uri.userInfo.isNotEmpty) {
      return null;
    }
    final query = uri.queryParametersAll;
    final keys = query['key'];
    if (keys == null || keys.length != 1 || !isPeerFingerprint(keys.single)) {
      return null;
    }
    final fingerprint = keys.single;
    if (uri.path == '/v1' && query.length == 1) {
      return (fingerprint: fingerprint, name: null, address: null);
    }
    if (uri.path == '/v3' && query.length == 2) {
      final names = query['name'];
      final name = names?.length == 1 ? names!.single.trim() : '';
      if (name.isEmpty || name.contains(_control)) return null;
      return (fingerprint: fingerprint, name: name, address: null);
    }
    if (uri.path != '/v2' || query.length != 3) return null;
    final route = switch (query['route']) {
      ['yggdrasil'] => PeerRoute.yggdrasil,
      ['tor'] => PeerRoute.tor,
      _ => null,
    };
    final endpoints = query['addr'];
    if (route == null || endpoints == null || endpoints.length != 1) {
      return null;
    }
    final address = PeerInviteAddress.parse(route, endpoints.single);
    if (address == null ||
        peerInviteLink(fingerprint, address: address) != value) {
      return null;
    }
    return (fingerprint: fingerprint, name: null, address: address);
  } on FormatException {
    return null;
  }
}
