import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as path;

import '../peer/peer_routes.dart';
import '../peer/tracker_catalog.dart';
import '../profile/preview_profile.dart';
import '../profile/sealed_text.dart';
import 'socks.dart';

/// Public Yggdrasil nodes of the Kotlin client.
const publicMeshPeers = [
  'tls://95.217.35.92:1337',
  'tls://ygg-msk-1.averyan.ru:8362',
  'tls://yggno.de:18227',
  'tls://45.147.200.202:443',
  'tls://45.95.202.21:443',
  'tls://ru2.cert.dev:7041',
  'tls://ygg-ru.lskd.pw:30042',
  'tls://ygg.med-dev-systems.ru:6221',
  'tls://box.paulll.cc:13338',
  'tls://srv.itrus.su:7992',
  'tls://37.192.232.33:442',
  'tls://ekb.itrus.su:7992',
  'tls://vix.duckdns.org:36014',
  'tls://kursk.cleverfox.org:15015',
  'tls://yg-vvo.magicum.net:29331',
  'tls://204.168.147.93:1337',
  'tls://ygg-hel-1.wgos.org:45171',
  'tls://ygg.mkg20001.io:443',
  'tls://ygg1.mk16.de:1338?key=0000000087ee9949eeab56bd430ee8f324cad55abf3993ed9b9be63ce693e18a',
  'tls://ygg2.mk16.de:1338?key=000000d80a2d7b3126ea65c8c08fc751088c491a5cdd47eff11c86fa1e4644ae',
  'tls://159.195.4.143:9001',
  'tls://helium.avevad.com:1337',
  'tls://ygg-oracle.axxa.dev:18080',
  'tls://64.226.122.118:10000',
  'tls://yggdrasil.neilalexander.dev:64648?key=ecbbcb3298e7d3b4196103333c3e839cfe47a6ca47602b94a6d596683f6bb358',
  'tls://n.ygg.yt:443',
  'tls://b.ygg.yt:443',
  'tls://g.ygg.yt:443',
  'tls://des.8px.sk:4321',
  'tls://reticulum.me:12393?key=a3d411280dfc350a4484aa3da5feb0407518c5820cbb011d5620347769b26665',
];

final _peerKey = RegExp(r'^key=[0-9a-f]{64}$');

/// The address of a Yggdrasil node, or null if [text] is not one.
Uri? parseMeshPeer(String text) {
  final uri = Uri.tryParse(text);
  if (text.length > 320 ||
      text.contains(',') ||
      uri == null ||
      !const {'tcp', 'tls'}.contains(uri.scheme) ||
      uri.host.isEmpty ||
      !uri.hasPort ||
      uri.port < 1 ||
      uri.port > 65535 ||
      uri.userInfo.isNotEmpty ||
      uri.path.isNotEmpty ||
      uri.hasFragment ||
      uri.hasQuery && !_peerKey.hasMatch(uri.query)) {
    return null;
  }
  return uri;
}

/// Whether [text] may be a tracker. The engine checks it again.
bool isTracker(String text) {
  final uri = Uri.tryParse(text);
  return text.length <= 512 &&
      uri != null &&
      const {'http', 'https', 'udp'}.contains(uri.scheme) &&
      uri.host.isNotEmpty &&
      uri.userInfo.isEmpty &&
      !uri.hasFragment &&
      (uri.scheme != 'udp' || uri.hasPort);
}

/// The route a tracker is reached on: Yggdrasil addresses are 200::/7.
PeerRoute trackerRoute(String text) {
  final host = Uri.parse(text).host;
  final address = InternetAddress.tryParse(host);
  return address != null &&
          address.type == InternetAddressType.IPv6 &&
          address.rawAddress.first & 0xfe == 2
      ? PeerRoute.yggdrasil
      : PeerRoute.direct;
}

/// When this device's internet address is told to friends, trackers and the
/// DHT. [auto] hides it while Yggdrasil works.
enum AddressPolicy { always, auto, never }

/// Which routes may be used at all, as the policies of the Kotlin client.
enum NetworkMode {
  any,
  overlays,
  mesh,
  tor;

  bool allows(PeerRoute route) => switch (this) {
    NetworkMode.any => true,
    NetworkMode.overlays => route != PeerRoute.direct,
    NetworkMode.mesh => route == PeerRoute.yggdrasil,
    NetworkMode.tor => route == PeerRoute.tor,
  };

  Iterable<PeerRoute> get routes => PeerRoute.values.where(allows);
}

/// What the user chose about the network, sealed: it says where this device
/// can be met.
class NetworkSettings extends ChangeNotifier {
  NetworkSettings(this._profile);

  static const maxCustom = 32;

  /// More nodes cost traffic without making the mesh faster.
  static const maxMeshPeers = 8;

  /// A search asks at most this many.
  static const maxTrackers = 16;

  final PreviewProfile _profile;
  bool _public = true;
  final _meshOff = <String>{};
  final _mesh = <String, bool>{};
  final _trackersOff = <String>{};
  final _trackers = <String, bool>{};
  bool _dht = true;
  String _bootstrap = '';
  bool _proxyOn = false;
  String _proxy = '';
  AddressPolicy _address = AddressPolicy.always;
  NetworkMode _mode = NetworkMode.any;
  bool _vpn = false;
  bool _mapping = false;
  // A new profile chooses in the introduction; an older one was never asked.
  bool _discoverable = true;
  bool _discoverableDirect = false;

  /// Milliseconds to each checked node; null if it did not answer.
  final _delays = <String, int?>{};
  Future<void> _order = Future.value();

  Future<SealedText> _file() async => SealedText(
    File(path.join((await _profile.directory()).path, 'network-settings')),
    'network-settings',
  );

  /// [before] is the node an earlier version used, empty for none, or null if
  /// Yggdrasil never ran: then nothing was decided yet.
  Future<void> load({String? before}) async {
    final file = await _file();
    final text = await file.load();
    if (text == null) {
      // Nobody knows what was chosen: rather no connection than one that shows
      // the address.
      if (await file.file.exists()) _mode = NetworkMode.tor;
      if (before == null) return;
      // Nobody asked this device to contact public nodes.
      _public = false;
      if (parseMeshPeer(before) != null) _mesh[before] = true;
      await _save();
      return;
    }
    _mode = NetworkMode.tor; // unless the text says another
    try {
      final value = jsonDecode(text) as Map;
      // Earlier versions had none.
      _mode = NetworkMode.values.byName(
        value['mode'] as String? ?? NetworkMode.any.name,
      );
      Map<String, bool> entries(String key) =>
          (value[key] as Map).cast<String, bool>();
      _public = value['public'] as bool;
      _meshOff.addAll((value['meshOff'] as List).cast<String>());
      _mesh.addAll({
        for (final entry in entries('mesh').entries)
          if (parseMeshPeer(entry.key) != null) entry.key: entry.value,
      });
      _trackersOff.addAll((value['trackersOff'] as List).cast<String>());
      _trackers.addAll({
        for (final entry in entries('trackers').entries)
          if (isTracker(entry.key)) entry.key: entry.value,
      });
      _dht = value['dht'] as bool;
      _bootstrap = value['bootstrap'] as String;
      // Earlier versions knew neither.
      final proxy = value['proxy'] as String? ?? '';
      if (parseProxy(proxy) != null) {
        _proxy = proxy;
        _proxyOn = value['proxyOn'] as bool;
      }
      _vpn = value['vpn'] as bool? ?? false;
      _mapping = value['mapping'] as bool? ?? false;
      _discoverable = value['discoverable'] as bool? ?? false;
      _discoverableDirect = value['discoverableDirect'] as bool? ?? false;
      _address = AddressPolicy.values.byName(
        value['address'] as String? ?? AddressPolicy.always.name,
      );
      for (final MapEntry(:key, value: delay)
          in (value['delays'] as Map).entries) {
        _delays[key as String] = delay as int?;
      }
    } catch (_) {
      // Defaults.
    }
    notifyListeners();
  }

  NetworkMode get mode => _mode;

  /// [MessengerHub.setNetworkMode] applies it.
  Future<void> setMode(NetworkMode mode) {
    _mode = mode;
    return _save();
  }

  Future<void> _save() {
    notifyListeners();
    return _order = _order.catchError((Object _) {}).then((_) async {
      await (await _file()).save(
        jsonEncode({
          'public': _public,
          'meshOff': [..._meshOff],
          'mesh': _mesh,
          'trackersOff': [..._trackersOff],
          'trackers': _trackers,
          'dht': _dht,
          'bootstrap': _bootstrap,
          'proxyOn': _proxyOn,
          'proxy': _proxy,
          'address': _address.name,
          'mode': _mode.name,
          'vpn': _vpn,
          'mapping': _mapping,
          'discoverable': _discoverable,
          'discoverableDirect': _discoverableDirect,
          'delays': _delays,
        }),
      );
    });
  }

  // Yggdrasil

  bool get usesPublicPeers => _public;
  Map<String, bool> get customPeers => Map.unmodifiable(_mesh);
  bool peerEnabled(String peer) => _mesh[peer] ?? !_meshOff.contains(peer);
  int? delay(String peer) => _delays[peer];
  bool checked(String peer) => _delays.containsKey(peer);

  /// Public nodes, those that answered fastest first.
  List<String> get publicPeers => _sorted(publicMeshPeers);

  List<String> _sorted(Iterable<String> peers) {
    final list = peers.toList();
    int rank(String peer) => !checked(peer) ? 1 << 20 : delay(peer) ?? 1 << 21;
    final place = {for (final (i, peer) in list.indexed) peer: i};
    return list..sort((a, b) {
      final byDelay = rank(a).compareTo(rank(b));
      return byDelay == 0 ? place[a]!.compareTo(place[b]!) : byDelay;
    });
  }

  /// The nodes to connect to: the user's own, then the best public ones.
  List<String> get meshPeers => [
    ..._sorted([
      for (final entry in _mesh.entries)
        if (entry.value) entry.key,
    ]),
    if (_public)
      for (final peer in publicPeers)
        if (peerEnabled(peer) && !_mesh.containsKey(peer)) peer,
  ].take(maxMeshPeers).toList();

  Future<void> setPublicPeers(bool used) {
    _public = used;
    return _save();
  }

  Future<void> setPeerEnabled(String peer, bool enabled) {
    if (_mesh.containsKey(peer)) {
      _mesh[peer] = enabled;
    } else {
      enabled ? _meshOff.remove(peer) : _meshOff.add(peer);
    }
    return _save();
  }

  /// False if it is not a node, or there are too many.
  Future<bool> addPeer(String text) async {
    final peer = text.trim();
    if (parseMeshPeer(peer) == null || _mesh.length >= maxCustom) return false;
    _mesh[peer] = true;
    await _save();
    return true;
  }

  Future<void> removePeer(String peer) {
    _mesh.remove(peer);
    _delays.remove(peer);
    return _save();
  }

  bool _checking = false;
  bool get checking => _checking;

  /// Checks a connection through the configured SOCKS5 proxy.
  Future<void> checkProxyTarget(String host, int port) =>
      askProxy(proxy, host: host, port: port);

  /// Connects to every node once and measures how long that takes. Each of
  /// them sees this device's address, or that of the proxy.
  Future<void> checkPeers() async {
    if (_checking || !_mode.allows(PeerRoute.yggdrasil)) return;
    _checking = true;
    notifyListeners();
    final waiting = [..._mesh.keys, if (_public) ...publicMeshPeers].iterator;
    Future<void> worker() async {
      while (waiting.moveNext()) {
        final peer = waiting.current;
        final uri = parseMeshPeer(peer)!;
        final through = proxy;
        final clock = Stopwatch()..start();
        try {
          if (through.isEmpty) {
            final socket = await Socket.connect(
              uri.host,
              uri.port,
              timeout: const Duration(seconds: 4),
            );
            socket.destroy();
          } else {
            await askProxy(through, host: uri.host, port: uri.port);
          }
          _delays[peer] = clock.elapsedMilliseconds;
        } catch (_) {
          _delays[peer] = null;
        }
        notifyListeners();
      }
    }

    try {
      await Future.wait([for (var i = 0; i < 8; i++) worker()]);
    } finally {
      _checking = false;
      await _save();
    }
  }

  // Trackers

  Map<String, bool> get customTrackers => Map.unmodifiable(_trackers);
  bool trackerEnabled(String url) =>
      _trackers[url] ?? !_trackersOff.contains(url);
  bool get dhtWanted => _dht;
  bool get dht => _dht && proxy.isEmpty;
  String get dhtBootstrap => _bootstrap;

  /// Whether a tracker can be asked now: a proxy does not carry UDP.
  bool trackerUsable(String url) =>
      proxy.isEmpty ||
      trackerRoute(url) != PeerRoute.direct ||
      !url.startsWith('udp:');

  /// The trackers a search on [route] asks.
  List<String> trackers(PeerRoute route) => [
    for (final entry in _trackers.entries)
      if (entry.value && trackerRoute(entry.key) == route) entry.key,
    for (final url in trackerCatalog[route] ?? const <String>[])
      if (trackerEnabled(url) && !_trackers.containsKey(url)) url,
  ].where(trackerUsable).take(maxTrackers).toList();

  Future<void> setTrackerEnabled(String url, bool enabled) {
    if (_trackers.containsKey(url)) {
      _trackers[url] = enabled;
    } else {
      enabled ? _trackersOff.remove(url) : _trackersOff.add(url);
    }
    return _save();
  }

  Future<bool> addTracker(String text) async {
    final url = text.trim();
    if (!isTracker(url) || _trackers.length >= maxCustom) return false;
    _trackers[url] = true;
    await _save();
    return true;
  }

  Future<void> removeTracker(String url) {
    _trackers.remove(url);
    return _save();
  }

  Future<void> setDht(bool used) {
    _dht = used;
    return _save();
  }

  Future<void> setDhtBootstrap(String address) {
    _bootstrap = address.trim();
    return _save();
  }

  // Proxy and own address

  /// The SOCKS5 proxy in use, or empty.
  String get proxy => _proxyOn ? _proxy : '';
  bool get proxyOn => _proxyOn;
  String get proxyAddress => _proxy;
  AddressPolicy get addressPolicy => _address;

  /// False if [address] is not a proxy. [MessengerHub.setProxy] applies it.
  Future<bool> setProxy(String address, {required bool on}) async {
    final text = address.trim();
    if (parseProxy(text) == null && (on || text.isNotEmpty)) return false;
    _proxy = text;
    _proxyOn = on;
    await _save();
    return true;
  }

  /// Whether Yggdrasil is a network of the whole system. Android only.
  bool get vpn => _vpn;

  Future<void> setVpn(bool used) {
    _vpn = used;
    return _save();
  }

  /// Whether this device announces its search address on trackers and
  /// strangers who found it may send requests.
  bool get discoverable => _discoverable;

  Future<void> setDiscoverable(bool on) {
    _discoverable = on;
    return _save();
  }

  /// Whether the address is also announced with this device's internet
  /// address, which the trackers then publish. Without it the device is found
  /// over Yggdrasil only.
  bool get discoverableDirect => _discoverableDirect;

  Future<void> setDiscoverableDirect(bool on) {
    _discoverableDirect = on;
    return _save();
  }

  /// Whether the router is asked to forward the Direct port.
  bool get portMapping => _mapping;

  Future<void> setPortMapping(bool used) {
    _mapping = used;
    return _save();
  }

  Future<void> setAddressPolicy(AddressPolicy policy) {
    _address = policy;
    return _save();
  }

  /// Everything as it was at first, without the user's own entries. The mode
  /// stays: without it, connections could show the address.
  Future<void> reset() {
    _public = true;
    _dht = true;
    _bootstrap = '';
    _proxyOn = false;
    _proxy = '';
    _address = AddressPolicy.always;
    _vpn = false;
    _mapping = false;
    for (final entries in [_meshOff, _trackersOff]) {
      entries.clear();
    }
    _mesh.clear();
    _trackers.clear();
    _delays.clear();
    return _save();
  }
}
