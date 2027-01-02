import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as path;

import '../engine/engine_service.dart';
import '../groups/group_models.dart';
import '../groups/groups.dart';
import '../peer/native_peer_api.dart';
import '../peer/peer_attachment.dart';
import '../peer/peer_message_store.dart';
import '../peer/peer_routes.dart';
import '../peer/windows/windows_routes.dart';
import '../media/file_previews.dart';
import '../media/media_files.dart';
import '../media/picture_sizes.dart';
import '../media/saved_gifs.dart';
import '../media/voice.dart';
import '../network/local_addresses.dart';
import '../network/network_settings.dart';
import '../network/route_poller.dart';
import '../network/traffic.dart';
import '../pictures/album_page.dart';
import '../profile/contact_book.dart';
import '../profile/peer_invite.dart';
import '../profile/picture_limits.dart';
import '../profile/preview_profile.dart';
import '../profile/user_profile.dart';
import '../stickers/builtin_stickers.dart';
import '../stickers/sticker_packs.dart';
import '../update/update_service.dart';
import '../wallpaper/chat_wallpapers.dart';
import 'chat_files.dart';
import 'hub_files.dart';
import 'route_keys.dart';
import 'tor_bridges.dart';

/// One conversation row: a saved contact, a peer with history, or both.
@immutable
class HubThread {
  const HubThread({
    required this.peer,
    required this.title,
    required this.presence,
    required this.typing,
    required this.saved,
    this.stalled = false,
    this.lastSeen,
    this.lastActivity,
    this.unread = 0,
    this.last,
    this.muted = false,
    this.blocked = false,
    this.verified = false,
    this.profile = const UserProfile(),
  });

  final String peer;
  final String title;
  final PeerPresence presence;
  final bool typing;
  final bool saved;

  /// See [PeerState.stalled].
  final bool stalled;
  final DateTime? lastSeen;
  final DateTime? lastActivity;
  final int unread;
  final PeerMessage? last;
  final bool muted;
  final bool blocked;

  /// The user compared the fingerprint.
  final bool verified;

  /// What the contact shows about itself; [title] is this user's name for it.
  final UserProfile profile;

  /// The presence to show: a stalled session reads as connecting, while
  /// [presence] still decides what may be sent.
  PeerPresence get shownPresence => stalled && presence == PeerPresence.online
      ? PeerPresence.connecting
      : presence;
}

class HistoryClearResult {
  const HistoryClearResult({
    required this.historyCleared,
    required this.attachmentsCleaned,
    required this.listRefreshed,
  });

  final bool historyCleared;
  final bool attachmentsCleaned;
  final bool listRefreshed;

  bool get complete => historyCleared && attachmentsCleaned && listRefreshed;
}

class ChatDeletionResult {
  const ChatDeletionResult({
    required this.historyCleared,
    required this.contactRemoved,
    required this.attachmentsCleaned,
    required this.contactStateCleaned,
    required this.listRefreshed,
  });

  final bool historyCleared;
  final bool contactRemoved;
  final bool attachmentsCleaned;
  final bool contactStateCleaned;
  final bool listRefreshed;

  bool get complete =>
      historyCleared &&
      contactRemoved &&
      attachmentsCleaned &&
      contactStateCleaned &&
      listRefreshed;
}

class HistoryClearException implements Exception {
  const HistoryClearException(this.cause, this.result);

  final Object cause;
  final HistoryClearResult result;

  @override
  String toString() => 'History clearing failed: $cause';
}

class ChatDeletionException implements Exception {
  const ChatDeletionException(
    this.cause, {
    required this.historyCleared,
    this.contactRemoved = false,
  });

  final Object cause;
  final bool historyCleared;
  final bool contactRemoved;

  @override
  String toString() => 'Chat deletion failed: $cause';
}

class _ContactRemovalResult {
  const _ContactRemovalResult({
    required this.stateCleaned,
    required this.listRefreshed,
  });

  final bool stateCleaned;
  final bool listRefreshed;
}

/// Owns the engine, the message history and the address book for the whole
/// application. Screens read state from it and never manage connections.
///
/// Delivery: a message is stored first, sent while the peer is online, and
/// marked delivered only by the peer's receipt, which the peer sends after it
/// stored the message. Unreceipted messages are resent on reconnect and every
/// [_resendInterval]; the receiver deduplicates by ID.
class MessengerHub extends ChangeNotifier {
  MessengerHub._(this.profile, this.engine, this.store, this._contacts);

  static const _window = 16;
  static const _resendInterval = Duration(seconds: 5);
  // The Kotlin client does not confirm deletions.
  static const _maxControlTries = 3;

  final PreviewProfile profile;
  final EngineService engine;
  final PeerMessageStore store;
  final ContactBook _contacts;
  final _changes = StreamController<String>.broadcast();
  final _pumping = <String>{};
  final _wasOnline = <String>{};
  List<ContactRecord> _records = const [];
  List<PeerThread> _history = const [];
  final _files = <String, HubFiles>{};
  final _stickerPackRequests = <(String, String)>{};
  StreamSubscription<void>? _events;
  Timer? _resend;
  final _textExpiry = <(String, String), Timer>{};
  Set<String>? _addresses;
  List<String>? _published;
  late final _keys = RouteKeys(profile, engine.routeKey);
  late final groups = Groups(this);

  /// Applied when Tor starts, or by [applyTorBridges].
  late final bridges = TorBridgeStore(profile);
  int? _directPort;
  bool _closed = false;
  final _routes = <PeerRoute, _OverlayRoute>{};
  static const _android = MethodChannel('2pchat/engine');

  /// Called after an incoming message was stored for the first time.
  void Function(String peer)? onIncoming;

  /// Emits a peer whenever its stored conversation changed.
  Stream<String> get conversationChanged => _changes.stream;

  String get fingerprint => engine.fingerprint;
  int? get directPort => _directPort;
  String verificationCode(String peer) =>
      fingerprintVerificationCode(fingerprint, peer);

  static String fingerprintVerificationCode(String first, String second) {
    final keys = [first, second]..sort();
    final hex = sha256.convert(utf8.encode(keys.join(':'))).toString();
    return [for (var i = 0; i < 24; i += 4) hex.substring(i, i + 4)]
        .join(' ')
        .toUpperCase();
  }

  Future<void> setOneTimeScreenSecure(bool enabled) async {
    if (Platform.isAndroid || Platform.isWindows) {
      await _android.invokeMethod<void>('oneTimeSecure', enabled);
    }
  }

  Future<void> _purgeViewedFiles() async {
    for (final (:peer, :message) in await store.viewedFiles()) {
      final file = message.file;
      if (file == null) continue;
      if (message.outgoing) {
        previews.forgetOneTime(peer, file.meta, outgoing: true);
        await _removeFile(peer, file, outgoing: true);
      } else {
        await finishOneTimeMedia(peer, message);
      }
    }
  }

  Future<DateTime?> oneTimeTextDeadline(String peer, String id) =>
      store.oneTimeTextDeadline(peer, id);

  Future<void> expireOneTimeText(
    String peer,
    String id,
    DateTime deadline,
  ) async {
    if (await store.expireOneTimeText(peer, id, deadline)) {
      await _changed(peer);
    }
  }

  Future<void> _restoreTextExpiry() async {
    for (final item in await store.expiringTexts()) {
      _scheduleTextExpiry(item.peer, item.id, item.expiresAt);
    }
  }

  void _scheduleTextExpiry(String peer, String id, DateTime deadline) {
    final key = (peer, id);
    _textExpiry.remove(key)?.cancel();
    final delay = deadline.difference(DateTime.now());
    _textExpiry[key] = Timer(delay.isNegative ? Duration.zero : delay, () {
      _textExpiry.remove(key);
      if (_closed) return;
      unawaited(_expireText(peer, id, deadline));
    });
  }

  Future<void> _expireText(String peer, String id, DateTime deadline) async {
    try {
      if (await store.expireOneTimeText(peer, id, deadline)) {
        await _changed(peer);
      } else if (DateTime.now().isBefore(deadline)) {
        _scheduleTextExpiry(peer, id, deadline);
      }
    } catch (_) {
      if (!_closed) {
        _scheduleTextExpiry(
          peer,
          id,
          DateTime.now().add(const Duration(seconds: 1)),
        );
      }
    }
  }

  Future<DateTime?> openOneTimeText(String peer, String id) async {
    final deadline = await store.openOneTimeText(peer, id);
    if (deadline != null) {
      _scheduleTextExpiry(peer, id, deadline);
      _history = await store.threads();
      notifyListeners();
      unawaited(_pump(peer));
    } else {
      await _changed(peer);
    }
    return deadline;
  }

  Future<void> _restoreUnopenedText([String? onlyPeer]) async {
    for (final item in await store.unopenedTexts()) {
      if (onlyPeer != null && item.peer != onlyPeer) continue;
      await engine.sendReceipt(item.peer, item.id).catchError((Object _) {});
    }
  }

  static Future<MessengerHub> open(PreviewProfile profile) async {
    final directory = await profile.directory();
    final engine = await EngineService.open(directory.path);
    PeerMessageStore? store;
    try {
      store = await PeerMessageStore.open(profile);
      await store.bindIdentity(engine.fingerprint);
      final hub = MessengerHub._(profile, engine, store, ContactBook(profile));
      await hub._start();
      return hub;
    } catch (_) {
      await store?.close();
      await engine.close();
      rethrow;
    }
  }

  Future<void> _start() async {
    engine.addListener(_onEngineChange);
    await groups.open();
    // In order: an edit must find the message that arrived before it.
    _events = engine.messages.asyncMap(_onEvent).listen(null);
    _resend = Timer.periodic(_resendInterval, (_) {
      _pumpAll();
      unawaited(_watchNetwork());
      unawaited(traffic.refresh().catchError((Object _) {}));
    });
    await _choices.load();
    await reloadContacts();
    await engine.setGroupAutoReceive(autoReceiveMiB).catchError((Object _) {});
    await _purgeViewedFiles();
    await _restoreTextExpiry();
    await _restoreUnopenedText();
    await wallpapers.load([for (final r in _records) r.fingerprint]);
    wallpapers
      ..onShared = _wallpaperNotice
      ..addListener(_pumpAll);
    await stickers.load();
    await gifs.load();
    await network.load(before: await _previousMeshPeer());
    await traffic.load();
    for (final MapEntry(key: peer, value: ask) in _choices.asked.entries) {
      await engine
          .setForwarding(peer, restricted: ask)
          .catchError((Object _) {});
    }
    final own = await _shown.load(null);
    _ownProfile = await _lightProfile(own);
    if (_ownProfile != own) await _shown.save(null, _ownProfile);
    // Also an empty one: the engine then knows that there is nothing to show.
    await engine.setProfile(_ownProfile).catchError((Object _) {});
    for (final record in _records) {
      final shown = await _shown.load(record.fingerprint);
      if (!shown.isEmpty) _profiles[record.fingerprint] = shown;
    }
    try {
      // Before anything connects.
      await engine.setRoutes(network.mode.routes);
      await engine.setProxy(network.proxy);
      if (network.mode.allows(PeerRoute.direct)) {
        _directPort = await engine.startRoute(PeerRoute.direct);
      }
    } on EngineFailure {
      // Direct stays unavailable; overlay routes and history still work.
    }
    for (final route in await _savedRoutes()) {
      if (!network.mode.allows(route)) {
        _paused.add(route);
        continue;
      }
      unawaited(startRoute(route).catchError((Object _) {}));
    }
    unawaited(_watchNetwork());
    notifyListeners();
  }

  /// Status of an overlay route started by [startRoute]; null when stopped.
  RouteStatus? routeStatus(PeerRoute route) => route == PeerRoute.direct
      ? routeState(
          ready: _directPort != null,
          endpoint: _directPort == null ? null : '127.0.0.1:$_directPort',
        ).status
      : _routes[route]?.status;

  /// Starts Yggdrasil or Tor for the engine and remembers the choice. The
  /// engine listens first; the platform process forwards inbound streams to
  /// that port, and dials start once the process reports its local proxy.
  Future<void> startRoute(PeerRoute route) async {
    if (route == PeerRoute.direct || _routes.containsKey(route) || _closed) {
      return;
    }
    if (!network.mode.allows(route)) throw const EngineFailure('route');
    final meshPeer = route == PeerRoute.yggdrasil
        ? network.meshPeers.join(',')
        : '';
    final overlay = _OverlayRoute(meshPeer);
    bool stopped() => _closed || _routes[route] != overlay;
    final proxy = network.proxy;
    _routes[route] = overlay;
    notifyListeners();
    try {
      final key = await _keys.load(route);
      if (stopped()) return;
      final bridgeLines = route == PeerRoute.tor
          ? torBridgeLines(await bridges.load())
          : const <String>[];
      if (stopped()) return;
      overlay.bridges = bridgeLines;
      final port = await engine.startRoute(route);
      if (stopped()) return;
      // Without the permission it works as before.
      overlay.vpn =
          route == PeerRoute.yggdrasil &&
          Platform.isAndroid &&
          network.vpn &&
          await _android.invokeMethod<bool>('vpnReady') == true;
      if (stopped()) return;
      if (Platform.isWindows) {
        final handle = await openWindowsRoute(
          route,
          port,
          meshPeer,
          profile,
          superviseTor: (pid) => engine.superviseRoute(route, pid),
          key: key,
          bridges: bridgeLines,
          proxy: proxy,
        );
        // Stopped while the process was starting.
        if (stopped()) {
          await handle.close();
          return;
        }
        overlay.handle = handle;
      } else {
        await _android.invokeMethod<Object?>('routeOpen', {
          'route': route.name,
          'port': port,
          'meshPeer': meshPeer,
          'key': key.key,
          'bridges': bridgeLines,
          'proxy': proxy,
          'vpn': overlay.vpn,
        });
        // Android processes opens and closes in order. A second close here
        // could stop a replacement route.
      }
      if (stopped()) return;
      final poller = RoutePoller(() => _watchRoute(route, overlay));
      overlay.poller = poller;
      await Future.wait([_saveRoutes(), poller.refresh()]);
    } catch (error) {
      if (stopped()) return;
      overlay.status = routeState(
        failed: true,
        bootstrapIssue: switch (error) {
          PeerFailure(:final code) => code,
          _ => null,
        },
      ).status;
      notifyListeners();
      rethrow;
    }
  }

  Future<void> stopRoute(PeerRoute route) async {
    final overlay = _routes.remove(route);
    overlay?.poller?.close();
    notifyListeners();
    if (overlay == null) return;
    try {
      await overlay.handle?.close();
      if (Platform.isAndroid) {
        await _android.invokeMethod<void>('routeClose', {'route': route.name});
      }
    } finally {
      await engine.stopRoute(route).catchError((Object _) {});
      await _saveRoutes();
      await _publishAddresses();
    }
  }

  /// Replaces the key of a running overlay route and with it the address.
  /// Connected contacts learn the new one; others cannot dial this device
  /// until it connects to them.
  Future<void> renewAddress(PeerRoute route) async {
    final overlay = _routes[route];
    if (overlay == null) return;
    await stopRoute(route);
    await _keys.forget(route);
    await startRoute(route);
  }

  /// Routes that run again when the mode allows them.
  final _paused = <PeerRoute>{};
  Future<void> _modeChange = Future.value();

  /// Uses only the routes of [mode] from now on. Connections over others end.
  Future<void> setNetworkMode(NetworkMode mode) =>
      _modeChange = _modeChange.catchError((Object _) {}).then((_) async {
        await network.setMode(mode);
        await _useRoutes({...mode.routes});
      });

  /// Ends all connections and allows no new ones, or goes back to the mode the user
  /// chose. It is not remembered.
  Future<void> setOffline(bool offline) =>
      _modeChange = _modeChange.catchError((Object _) {}).then((_) async {
        // The engine forgets these without a direct route.
        _mapped = _upgrades = _lookup = null;
        _announced.clear();
        await _useRoutes(offline ? const {} : {...network.mode.routes});
      });

  Future<void> _useRoutes(Set<PeerRoute> allowed) async {
    await engine.setRoutes(allowed);
    if (!allowed.contains(PeerRoute.direct)) {
      _directPort = null;
    } else {
      _directPort ??= await engine.startRoute(PeerRoute.direct);
    }
    for (final route in _routes.keys.toList()) {
      if (allowed.contains(route)) continue;
      _paused.add(route);
      await stopRoute(route);
    }
    for (final route in _paused.where(allowed.contains).toList()) {
      _paused.remove(route);
      unawaited(startRoute(route).catchError((Object _) {}));
    }
    await _publishAddresses();
    notifyListeners();
  }

  /// The one route the user allows for [peer], or null for any.
  PeerRoute? contactOnly(String peer) =>
      _records.where((r) => r.fingerprint == peer).map(_only).firstOrNull;

  /// What an unknown name means must not be more than it says.
  static PeerRoute? _only(ContactRecord record) =>
      record.only.isEmpty ? null : _route(record.only) ?? PeerRoute.tor;

  Future<void> setContactOnly(String peer, PeerRoute? only) async {
    await _contacts.saveOnly(peer, only?.name ?? '');
    await reloadContacts();
  }

  /// The route [peer] is limited to while it does not run, or null.
  PeerRoute? missingRoute(String peer) {
    final only = contactOnly(peer);
    return only == null || (routeStatus(only)?.ready ?? false) ? null : only;
  }

  /// Whether the user wants the internet address to stay untold now.
  bool get hidesAddress =>
      !network.mode.allows(PeerRoute.direct) ||
      switch (network.addressPolicy) {
        AddressPolicy.always => false,
        AddressPolicy.auto => routeStatus(PeerRoute.yggdrasil)?.ready ?? false,
        AddressPolicy.never => true,
      };

  Future<void> setAddressPolicy(AddressPolicy policy) async {
    await network.setAddressPolicy(policy);
    await _publishAddresses();
  }

  /// Whether Yggdrasil runs as a network of the system now.
  bool get vpnRunning => _routes[PeerRoute.yggdrasil]?.vpn ?? false;

  /// False if the user did not let this application be a VPN.
  Future<bool> setVpn(bool used) async {
    if (used && await _android.invokeMethod<bool>('vpnAsk') != true) {
      return false;
    }
    await network.setVpn(used);
    await applyMeshPeers();
    return true;
  }

  /// False if [address] is not a proxy. Connections that the choice concerns
  /// start again.
  Future<bool> setProxy(String address, {required bool on}) async {
    final before = network.proxy;
    if (!await network.setProxy(address, on: on)) return false;
    if (network.proxy == before) return true;
    await engine.setProxy(network.proxy);
    await applyMeshPeers();
    return true;
  }

  /// Forgets what the user chose about the network.
  Future<void> resetNetwork() async {
    final restart = network.proxy.isNotEmpty || network.vpn;
    await network.reset();
    if (restart) {
      await engine.setProxy('');
      await applyMeshPeers();
    }
    await _publishAddresses();
  }

  /// Gives the engine this device's current addresses, overlay ones first.
  Future<void> _publishAddresses() async {
    final port = _directPort;
    final hidden = hidesAddress;
    if (_closed) return;
    final local = [
      for (final overlay in _routes.values)
        if (overlay.status.ready) ?overlay.status.endpoint,
      if (port != null && !hidden) ...[
        if (publicDirectAddress.isNotEmpty) publicDirectAddress,
        for (final address in _addresses ?? const <String>{})
          joinAddress(address, port),
      ],
    ];
    await _applyDirect(hidden: hidden);
    await _applyDiscoverable();
    if (_closed || listEquals(local, _published)) return;
    _published = local;
    try {
      await engine.setLocalEndpoints(local);
    } on EngineFailure {
      _published = null;
    }
  }

  /// What the engine was last told to announce, by route; empty when nothing.
  final _announced = <PeerRoute, String>{};

  /// The search address of this profile, or null without a name.
  String? get searchAddress {
    final name = _ownProfile.name.trim();
    return name.isEmpty || engine.searchCode.isEmpty
        ? null
        : '$name#${engine.searchCode}';
  }

  /// A contact's advertised search address, when their shared profile has a name.
  String? searchAddressFor(String peer) {
    final name = shownProfile(peer).name.trim();
    if (name.isEmpty || !isPeerFingerprint(peer)) return null;
    final code = peerSearchCode(peer);
    return '$name#${code.substring(0, 8)}-${code.substring(8, 12)}-'
        '${code.substring(12, 16)}-${code.substring(16)}';
  }

  /// Whether others can find this device by its search address now.
  bool get discoverableNow => _announced.values.any((key) => key.isNotEmpty);

  Future<void> setDiscoverable(bool on) async {
    await network.setDiscoverable(on);
    await _applyDiscoverable();
  }

  Future<void> setDiscoverableDirect(bool on) async {
    await network.setDiscoverableDirect(on);
    await _applyDiscoverable();
  }

  /// Announces the search address on the trackers of every running route that
  /// may show this device: Direct only while its address may be known and not
  /// through the user's proxy, whose address the trackers would publish.
  Future<void> _applyDiscoverable() async {
    final name = _ownProfile.name.trim();
    for (final route in const [PeerRoute.direct, PeerRoute.yggdrasil]) {
      if (_closed) return;
      final status = routeStatus(route);
      final on =
          network.discoverable &&
          name.isNotEmpty &&
          (status?.ready ?? false) &&
          network.mode.allows(route) &&
          (route != PeerRoute.direct ||
              network.discoverableDirect &&
                  !hidesAddress &&
                  network.proxy.isEmpty);
      final trackers = on ? network.trackers(route) : const <String>[];
      final local = route == PeerRoute.direct ? '' : status?.endpoint ?? '';
      final relay = udpRelay(route);
      final key = on && trackers.isNotEmpty
          ? [name, ...trackers, local, relay].join('|')
          : '';
      if ((_announced[route] ?? '') == key) continue;
      try {
        await engine.setDiscoverable(
          route,
          key.isEmpty ? '' : name,
          trackers,
          local: local,
          udpRelay: relay,
        );
        _announced[route] = key;
        notifyListeners();
      } on EngineFailure {
        // The next look at the network tries again.
      }
    }
  }

  /// Strangers who found the search address and wait for an answer, with the
  /// route they came over.
  Map<String, PeerRoute> get requests => Map.unmodifiable(_requests);
  final _requests = <String, PeerRoute>{};

  /// The name and picture an open request gave of itself, or an empty
  /// profile. It is only a claim, kept in memory while the request is open.
  UserProfile statedProfile(String peer) =>
      _stated[peer] ?? const UserProfile();
  final _stated = <String, UserProfile>{};

  Future<void> _loadStated(String peer) async {
    UserProfile stated;
    try {
      stated = await engine.statedProfile(peer);
    } on EngineFailure {
      return;
    }
    final avatar = stated.avatar;
    if (avatar != null &&
        !await pictureFits(avatar, maxPixels: 16 * 1000 * 1000)) {
      stated = stated.copyWith(avatar: () => null);
    }
    // The request may have ended meanwhile.
    if (!_requests.containsKey(peer)) return;
    _stated[peer] = stated;
    notifyListeners();
  }

  /// Saves a stranger who sent a request as a contact.
  Future<void> acceptRequest(String peer, String name) async {
    final route = _requests[peer] ?? PeerRoute.direct;
    await engine.allowPairing(peer);
    await saveContact(peer, name, route: route);
    _requests.remove(peer);
    _stated.remove(peer);
    notifyListeners();
  }

  /// Ends a request; the stranger is refused for a day.
  Future<void> declineRequest(String peer) async {
    _requests.remove(peer);
    _stated.remove(peer);
    notifyListeners();
    await engine.declineRequest(peer).catchError((Object _) {});
  }

  PortMapping _mapping = (state: PortMappingState.off, endpoint: '');
  bool? _mapped;
  bool? _upgrades;
  bool? _lookup;
  String _looked = '';

  /// What became of asking the router to forward the port.
  PortMappingState get portMapping => _mapping.state;

  /// The internet address: what the router forwards, or else what others see
  /// with the same port, which the user may have forwarded.
  String get publicDirectAddress =>
      _mapping.endpoint.isNotEmpty ? _mapping.endpoint : _looked;

  Future<void> setPortMapping(bool used) async {
    await network.setPortMapping(used);
    await _publishAddresses();
  }

  /// A router is asked, and a direct path taken, only if the address may be
  /// known.
  Future<void> _applyDirect({required bool hidden}) async {
    try {
      final mapped = network.portMapping && !hidden && network.proxy.isEmpty;
      if (mapped != _mapped) {
        _mapped = mapped;
        await engine.setPortMapping(mapped);
      }
      // The address is asked only where it is not known otherwise and may be
      // of use: a mobile network alone lets nobody in.
      final own = [
        for (final address in _addresses ?? const <String>{})
          ?InternetAddress.tryParse(address),
      ].where((address) => address.type == InternetAddressType.IPv4);
      final lookup =
          !hidden &&
          network.proxy.isEmpty &&
          _mapping.endpoint.isEmpty &&
          own.isNotEmpty &&
          !own.any(isInternetAddress);
      if (lookup != _lookup) {
        _lookup = lookup;
        if (!lookup) _looked = '';
        await engine.setPublicLookup(lookup);
      }
      if (_upgrades == hidden || _upgrades == null) {
        _upgrades = !hidden;
        await engine.setUpgrades(!hidden);
      }
    } on EngineFailure {
      _mapped = _upgrades = _lookup = null;
    }
  }

  Future<void> _watchLookup() async {
    if (_lookup != true) return;
    final String found;
    try {
      found = await engine.publicEndpoint();
    } on EngineFailure {
      return;
    }
    // It may have been turned off meanwhile.
    if (_lookup != true || found == _looked) return;
    _looked = found;
    notifyListeners();
  }

  /// The addresses where [peer] was reached or said to be, best first.
  List<String> knownAddresses(String peer) {
    final known = engine.peer(peer)?.endpoints ?? const <String>[];
    if (known.isNotEmpty) return known;
    return _records
            .where((record) => record.fingerprint == peer)
            .firstOrNull
            ?.endpoints ??
        const [];
  }

  Future<void> _watchMapping() async {
    if (_mapped != true && _mapping.state == PortMappingState.off) return;
    final PortMapping mapping;
    try {
      mapping = await engine.portMapping();
    } on EngineFailure {
      return;
    }
    if (mapping == _mapping) return;
    _mapping = mapping;
    notifyListeners();
  }

  Future<bool> _watchRoute(PeerRoute route, _OverlayRoute overlay) async {
    if (_closed || _routes[route] != overlay) return false;
    final state = await _routeState(route, overlay);
    if (_closed || _routes[route] != overlay) return false;
    final status = state.status;
    if (overlay.vpn && status.bootstrapIssue == 'vpnRevoked') {
      // Another VPN runs now. Yggdrasil goes on beside it.
      await network.setVpn(false);
      await applyMeshPeers();
      return false;
    }
    final stable =
        status.ready &&
        !status.failed &&
        status == overlay.status &&
        overlay.proxy == state.proxy &&
        overlay.udpRelay == state.udpRelay;
    if (status != overlay.status) {
      overlay.status = status;
      notifyListeners();
    }
    overlay.udpRelay = state.udpRelay;
    if (status.ready &&
        state.proxy.isNotEmpty &&
        overlay.proxy != state.proxy) {
      await engine.startRoute(route, proxy: state.proxy);
      overlay.proxy = state.proxy;
    }
    if (!stable) await _publishAddresses();
    return stable;
  }

  Future<RouteState> _routeState(PeerRoute route, _OverlayRoute overlay) async {
    if (Platform.isWindows) {
      return overlay.handle?.state ?? routeState();
    }
    final reply = await _android.invokeMapMethod<String, Object?>(
      'routeStatus',
      {'route': route.name},
    );
    final status = reply ?? const {};
    return routeState(
      ready: status['ready'] == true,
      failed: status['failed'] == true,
      endpoint: status['endpoint'] as String?,
      meshPort: status['meshPort'] as int?,
      progress: status['progress'] as int?,
      bootstrapIssue: status['bootstrapIssue'] as String?,
      links: status['links'] as int?,
      proxy: status['proxy'] as String? ?? '',
      udpRelay: status['udpRelay'] as String? ?? '',
    );
  }

  Future<File> _routesFile() async =>
      File(path.join((await profile.directory()).path, 'engine-routes.json'));

  /// The node that an earlier version saved with a running Yggdrasil.
  Future<String?> _previousMeshPeer() async {
    try {
      return meshPeerBefore(await (await _routesFile()).readAsString());
    } catch (_) {
      return null;
    }
  }

  /// Null unless an earlier version wrote [routes]: this one names no node.
  @visibleForTesting
  static String? meshPeerBefore(String routes) {
    final mesh = (jsonDecode(routes) as Map)[PeerRoute.yggdrasil.name] as Map?;
    return mesh?['meshPeer'] as String?;
  }

  Future<List<PeerRoute>> _savedRoutes() async {
    try {
      final data = jsonDecode(await (await _routesFile()).readAsString());
      return [
        for (final key in (data as Map).keys)
          if (_route(key as String) case final route?
              when route != PeerRoute.direct)
            route,
      ];
    } catch (_) {
      return const [];
    }
  }

  // Both overlays may finish opening at once. Only one writer at a time
  // may use the temporary file, and the last snapshot must win.
  Future<void> _routeWrites = Future.value();

  Future<void> _saveRoutes() {
    final snapshot = {..._routes.keys, ..._paused};
    return _routeWrites = _routeWrites
        .catchError((Object _) {})
        .then((_) => _writeRoutes(snapshot));
  }

  Future<void> _writeRoutes(Set<PeerRoute> routes) async {
    final file = await _routesFile();
    final tmp = File('${file.path}.tmp');
    await tmp.writeAsString(
      jsonEncode({
        // Which nodes it uses is sealed with the network settings.
        for (final route in routes) route.name: const <String, Object?>{},
      }),
      flush: true,
    );
    await tmp.rename(file.path);
  }

  Future<void> _reload = Future.value();

  /// Re-reads the address book and hands it to the engine. In order: an older
  /// list must not take back what the user chose meanwhile.
  Future<void> reloadContacts() =>
      _reload = _reload.catchError((Object _) {}).then((_) => _readContacts());

  Future<void> _readContacts() async {
    _records = await _contacts.records();
    _history = await store.threads();
    await engine.setContacts([
      for (final record in _records)
        if (!isBlocked(record.fingerprint))
          if (_route(record.route) case final route?)
            (
              fingerprint: record.fingerprint,
              route: route,
              endpoints: record.endpoints,
              only: _only(record),
            ),
    ], blocked: _choices.blocked);
    notifyListeners();
  }

  Iterable<String> get keyWarnings sync* {
    for (final record in _records) {
      if (engine.peer(record.fingerprint)?.keyMismatch == true) {
        yield record.fingerprint;
      }
    }
  }

  List<HubThread> get threads {
    final names = {for (final r in _records) r.fingerprint: r.name};
    final activity = {for (final h in _history) h.peer: h};
    final order = [
      for (final h in _history) h.peer,
      for (final r in _records)
        if (!activity.containsKey(r.fingerprint)) r.fingerprint,
    ];
    return [
      for (final peer in order)
        if (isPeerFingerprint(peer))
          HubThread(
            peer: peer,
            title: names[peer] ?? '${peer.substring(0, 12)}…',
            presence: engine.peer(peer)?.presence ?? PeerPresence.offline,
            typing: engine.peer(peer)?.typing ?? false,
            stalled: engine.peer(peer)?.stalled ?? false,
            saved: names.containsKey(peer),
            lastSeen: engine.peer(peer)?.lastSeen,
            lastActivity: activity[peer]?.time,
            unread: activity[peer]?.unread ?? 0,
            last: activity[peer]?.last,
            muted: isMuted(peer),
            blocked: isBlocked(peer),
            verified: isVerified(peer),
            profile: _profiles[peer] ?? const UserProfile(),
          ),
    ];
  }

  HubThread? thread(String peer) =>
      threads.where((thread) => thread.peer == peer).firstOrNull;

  Future<PeerPage> page(String peer, {int? before}) =>
      store.page(peer, before: before);

  /// Stores [text] for [peer] and sends it as soon as the peer is online.
  Future<PeerMessage> send(
    String peer,
    String text, {
    PeerReply? reply,
    bool oneTime = false,
  }) async {
    final message = await store.enqueue(
      peer,
      text,
      reply: reply,
      oneTime: oneTime,
    );
    await _changed(peer);
    return message;
  }

  /// Changes this device's delivered message here and on the peer.
  Future<void> edit(String peer, String id, String text) async {
    if (await store.edit(peer, id, text, outgoing: true)) await _changed(peer);
  }

  Future<void> deleteMessage(
    String peer,
    PeerMessage message, {
    bool forPeer = false,
  }) async {
    if (await store.delete(
      peer,
      message.id,
      outgoing: message.outgoing,
      forPeer: forPeer,
    )) {
      if (message.file case final file?) {
        await _removeFile(peer, file, outgoing: message.outgoing);
      }
      await _changed(peer);
    }
  }

  /// Puts this user's [emoji] on [message], or takes it back if it is there.
  /// Several can be on one message at once.
  Future<void> react(String peer, PeerMessage message, String emoji) async {
    final there = message.reactions.contains((emoji: emoji, mine: true));
    final changed = there
        ? await store.unreact(
            peer,
            message.id,
            emoji,
            mine: true,
            outgoing: message.outgoing,
          )
        : await store.react(
            peer,
            message.id,
            emoji,
            mine: true,
            outgoing: message.outgoing,
          );
    if (changed) await _changed(peer);
  }

  /// Sends a copy of a message to another contact or to a group. The copy does
  /// not say where it came from.
  Future<void> forward(String from, PeerMessage message, String to) async {
    if (!mayForward(from)) return;
    final file = message.file;
    if (file?.oneTime == true) return;
    if (GroupFileRef.groupOf(to) case final group?) {
      if (file == null) return groups.sendText(group, message.text);
      return groups.sendFiles(group, [
        {'meta': file.meta, 'peer': from, 'outgoing': message.outgoing},
      ], caption: isSticker(file.name, file.size) ? '' : file.label);
    }
    if (file == null) {
      await send(to, message.text);
      return;
    }
    await _enqueueFile(
      to,
      (id) => engine.forwardFile(
        from,
        file.meta,
        file.name,
        id,
        outgoing: message.outgoing,
      ),
    );
  }

  /// The same for a message of a group.
  Future<void> forwardPost(String from, GroupPost post, String to) async {
    if (GroupFileRef.groupOf(to) case final group?) {
      if (post.files.isEmpty) return groups.sendText(group, post.text);
      return groups.sendFiles(group, [
        for (final index in Iterable<int>.generate(post.files.length))
          GroupFileRef(from, post.id, index).args,
      ], caption: post.text);
    }
    if (post.files.isEmpty) {
      await send(to, post.text);
      return;
    }
    if (post.files.any((file) => file.size < 1 || file.size > maxFile)) {
      throw const PeerFailure('attachmentSize');
    }
    final album = PeerMessageStore.newId();
    final count = post.files.length;
    final together =
        count > 1 &&
        post.files.every(
          (file) =>
              isVideoName(file.name) ||
              _pictures.contains(path.extension(file.name).toLowerCase()),
        );
    for (var index = 0; index < count; index++) {
      await _enqueueFile(
        to,
        (id) => engine.forwardGroupFile(
          GroupFileRef(from, post.id, index),
          id,
          caption: index == 0 ? post.text : '',
          album: together ? (id: album, index: index, count: count) : null,
        ),
        id: together ? '${album}_$index' : null,
      );
    }
  }

  static const maxFile = 100 * 1024 * 1024;

  late final wallpapers = ChatWallpapers(profile, engine);
  late final stickers = StickerPacks(profile, engine);
  late final gifs = SavedGifs(profile, engine);
  late final voice = VoicePlayback(engine, hideAddress: () => hidesAddress);
  late final posters = VideoPosters(engine);
  late final previews = FilePreviews(engine);
  late final network = NetworkSettings(profile);
  late final updates = UpdateService(this);
  late final traffic = TrafficUsage(profile, engine);

  static String newMessageId() => PeerMessageStore.newId();

  /// Sends a recording that is sealed already.
  Future<void> sendVoice(String peer, VoiceDraft draft) async {
    if (GroupFileRef.groupOf(peer) case final group?) {
      return groups.sendStored(group, draft.meta);
    }
    await _enqueueFile(peer, (_) async => draft.meta, id: draft.id);
  }

  Future<void> discardVoice(String peer, VoiceDraft draft) => engine.deleteFile(
    GroupFileRef.groupOf(peer) == null ? peer : fingerprint,
    draft.meta,
    outgoing: true,
  );

  /// Whether a running Yggdrasil uses other nodes than those chosen now.
  bool get meshPeersChanged {
    final running = _routes[PeerRoute.yggdrasil];
    return running != null && running.meshPeer != network.meshPeers.join(',');
  }

  /// Restarts Yggdrasil with the chosen nodes. The address stays.
  Future<void> applyMeshPeers() async {
    if (!_routes.containsKey(PeerRoute.yggdrasil)) return;
    await stopRoute(PeerRoute.yggdrasil);
    await startRoute(PeerRoute.yggdrasil);
  }

  /// Whether Tor runs with other bridges than [settings] ask for.
  bool torBridgesChanged(TorBridgeSettings settings) {
    final tor = _routes[PeerRoute.tor];
    if (tor == null) return false;
    final used = tor.bridges;
    // It could not even read the choice.
    if (used == null) return tor.status.failed;
    return !listEquals(used, torBridgeLines(settings));
  }

  /// Restarts Tor with the chosen bridges. The address stays.
  Future<void> applyTorBridges() async {
    if (!_routes.containsKey(PeerRoute.tor)) return;
    await stopRoute(PeerRoute.tor);
    await startRoute(PeerRoute.tor);
  }

  Future<String> createStickerPack(String title) => stickers.create(
    title,
    ownProfile.name.isEmpty ? '2PChat' : ownProfile.name,
  );

  Future<void> sendSticker(
    String peer,
    StickerPack pack,
    PackSticker sticker, {
    String? id,
  }) => _enqueueFile(
    peer,
    (id) => stickers.prepare(pack, sticker, peer, id),
    id: id,
  );

  /// Requests the complete sticker pack attached to a sticker from [peer].
  Future<void> requestStickerPack(String peer, String pack) async {
    final request = (peer, pack);
    final added = _stickerPackRequests.add(request);
    try {
      await engine.askStickers(peer, pack);
    } catch (_) {
      if (added) _stickerPackRequests.remove(request);
      rethrow;
    }
  }

  bool _requestedStickerPack(String peer, String meta) {
    try {
      final name = (jsonDecode(meta) as Map)['file_name'] as String? ?? '';
      final id = stickerPackFileId(name);
      return id != null && _stickerPackRequests.contains((peer, id));
    } catch (_) {
      return false;
    }
  }

  /// Claims the ready response so the chat opens its preview once.
  bool takeStickerPackRequest(String peer, PeerMessage message) {
    final file = message.file;
    if (file == null || file.state != FileState.ready) return false;
    final id = stickerPackFileId(file.name);
    return id != null && _stickerPackRequests.remove((peer, id));
  }

  /// Sends a saved GIF, as a new file.
  Future<void> sendGif(
    String peer,
    SavedGif gif, {
    bool oneTime = false,
  }) async {
    final data = await gifs.picture(gif);
    if (data == null) throw const PeerFailure('attachmentError');
    await _enqueueFile(
      peer,
      (id) => engine.prepareData(data, 'animation.gif', id, oneTime: oneTime),
    );
  }

  Future<void> sendBuiltinSticker(
    String peer,
    BuiltinSticker sticker, {
    String? id,
  }) =>
      _enqueueFile(peer, (id) => stickers.prepareBuiltin(sticker, id), id: id);

  /// Sends what the user drew, as a photo.
  Future<void> sendPicture(
    String peer,
    Uint8List png,
    String name, {
    String caption = '',
    bool oneTime = false,
  }) async {
    final photo = await engine.encodePicture(png, PictureFormat.photo);
    await _enqueueFile(
      peer,
      (id) => engine.prepareData(
        photo,
        name,
        id,
        caption: caption,
        oneTime: oneTime,
      ),
    );
  }

  /// The picture of a sticker message, or null if it is not one.
  Future<Uint8List?> sticker(String peer, PeerMessage message) async {
    try {
      return await engine.readSticker(
        peer,
        message.file!.meta,
        outgoing: message.outgoing,
      );
    } on EngineFailure {
      return null;
    }
  }

  Future<void> _wallpaperNotice(
    String peer, {
    required bool outgoing,
    required bool removed,
  }) => _notice(
    peer,
    removed ? noticeWallpaperRemoved : noticeWallpaperSet,
    outgoing: outgoing,
  );

  /// Sends a pack to a contact that asked for it.
  Future<void> _answerPack(String peer, String id) async {
    final pack = stickers.sharedPack(peer, id);
    if (pack == null) return;
    await _enqueueFile(peer, (id) => stickers.export(pack, id));
  }

  late final _choices = _ContactChoices(profile);
  static const autoReceiveOptions = [0, 1, 5, 10, 25];
  int get autoReceiveMiB => _choices.autoReceiveMiB;

  Future<void> setAutoReceiveMiB(int limit) async {
    if (!autoReceiveOptions.contains(limit)) throw ArgumentError.value(limit);
    final previous = autoReceiveMiB;
    _choices.autoReceiveMiB = limit;
    try {
      await _choices.save();
    } catch (_) {
      _choices.autoReceiveMiB = previous;
      rethrow;
    }
    await engine.setGroupAutoReceive(limit).catchError((Object _) {});
    notifyListeners();
  }

  /// Whether pages of links in messages are asked for their title and picture.
  /// The language chosen for dictation; null until there was a choice.
  String? get dictationLanguage => _choices.dictationLanguage;

  Future<void> setDictationLanguage(String code) {
    _choices.dictationLanguage = code;
    return _choices.save();
  }

  bool get linkPreviews => _choices.linkPreviews;

  Future<void> setLinkPreviews(bool on) async {
    _choices.linkPreviews = on;
    _links.clear();
    notifyListeners();
    await _choices.save();
  }

  /// What was asked lately, in memory only.
  final _links = <String, Future<LinkPreview?>>{};

  /// What the page at [address] says about itself; null if it cannot be asked
  /// now or says nothing. With [torOnly] it is asked over Tor or not at all.
  Future<LinkPreview?> linkPreview(String address, {bool torOnly = false}) {
    if (!linkPreviews) return Future.value();
    final tor = torOnly || hidesAddress;
    final key = '$tor $address';
    if (_links.length >= 100 && !_links.containsKey(key)) {
      _links.remove(_links.keys.first);
    }
    return _links[key] ??= () async {
      try {
        return await engine.linkPreview(address, tor: tor);
      } on EngineFailure catch (failure) {
        // Only the page itself has the last word; a route may come later.
        if (failure.code != 'link') unawaited(_links.remove(key));
        return null;
      }
    }();
  }

  bool isMuted(String peer) => _choices.muted.contains(peer);

  Future<void> setMuted(String peer, bool muted) async {
    muted ? _choices.muted.add(peer) : _choices.muted.remove(peer);
    notifyListeners();
    await _choices.save();
  }

  bool isBlocked(String peer) => _choices.blocked.contains(peer);

  /// Everyone the user blocked, also who is no contact.
  List<String> get blocked => [..._choices.blocked];

  /// Ends the connection with [peer] and takes nothing from it any more. The
  /// contact and the conversation stay, for when it is unblocked.
  Future<void> setBlocked(String peer, bool blocked) async {
    if (!(blocked
        ? _choices.blocked.add(peer)
        : _choices.blocked.remove(peer))) {
      return;
    }
    if (blocked) {
      _requests.remove(peer);
      _stated.remove(peer);
    }
    notifyListeners();
    try {
      await _choices.save();
    } catch (_) {
      blocked ? _choices.blocked.remove(peer) : _choices.blocked.add(peer);
      notifyListeners();
      rethrow;
    }
    await reloadContacts();
  }

  /// Whether the user compared the fingerprint of [peer]. Only the user sets
  /// it; a contact cannot make itself verified.
  bool isVerified(String peer) => _choices.verified.contains(peer);

  Future<void> setVerified(String peer, bool verified) async {
    if (verified) {
      _choices.verified.add(peer);
    } else {
      _choices.verified.remove(peer);
    }
    notifyListeners();
    await _choices.save();
  }

  /// Asks an online contact to compare fingerprints.
  Future<void> askVerification(String peer) async {
    await engine.sendVerification(peer, VerificationState.request);
    await _notice(peer, noticeVerifyRequest, outgoing: true);
  }

  /// Tells a contact whether its fingerprint is right. The own decision stays
  /// also if the contact is not reached.
  Future<void> answerVerification(String peer, {required bool right}) async {
    await setVerified(peer, right);
    await engine.sendVerification(
      peer,
      right ? VerificationState.yes : VerificationState.no,
    );
    await _notice(
      peer,
      right ? noticeVerifyYes : noticeVerifyNo,
      outgoing: true,
    );
  }

  Future<void> _notice(
    String peer,
    String text, {
    required bool outgoing,
  }) async {
    await store.addNotice(peer, text, outgoing: outgoing);
    await _changed(peer);
  }

  /// Whether this user asked [peer] not to forward.
  bool asksNotToForward(String peer) => _choices.asked[peer] ?? false;

  /// Either side's request applies to the whole conversation.
  bool mayForward(String peer) =>
      !asksNotToForward(peer) && !_choices.restricted.contains(peer);

  Future<void> askNotToForward(String peer, bool ask) async {
    _choices.asked[peer] = ask;
    notifyListeners();
    await _choices.save();
    await engine.setForwarding(peer, restricted: ask);
  }

  Future<void> pin(String peer, PeerMessage? message) async {
    await store.pin(peer, message);
    await _changed(peer);
  }

  /// The message that [reply] quotes; null when it was deleted or never came.
  /// A reply to a message of the other side is tried there first.
  Future<PeerMessage?> quoted(String peer, PeerMessage reply) async {
    final id = reply.reply?.id;
    if (id == null || id.isEmpty) return null;
    final first = !reply.outgoing;
    return await store.message(peer, id, outgoing: first) ??
        await store.message(peer, id, outgoing: !first);
  }

  Future<PeerMessage?> pinned(String peer) async =>
      (await store.pinned(peer)).message;

  /// A small picture of a complete file message, or null.
  Future<Uint8List?> picture(String peer, PeerMessage message) async {
    final file = message.file;
    if (file == null ||
        !isPicture(file) ||
        (file.oneTime && !message.outgoing)) {
      return null;
    }
    try {
      final bytes = await engine.readFile(
        peer,
        file.meta,
        outgoing: message.outgoing,
      );
      return await pictureFits(bytes) ? bytes : null;
    } on EngineFailure {
      return null;
    }
  }

  static const _pictures = ['.jpg', '.jpeg', '.png', '.gif', '.webp', '.bmp'];

  /// Whether a file is shown as a picture. The name only decides whether to
  /// try; the decoder decides what it is.
  static bool isPicture(PeerFile file) =>
      file.size <= 8 * 1024 * 1024 &&
      !file.oneTime &&
      file.state != FileState.viewed &&
      file.state != FileState.offered &&
      file.state != FileState.receiving &&
      file.state != FileState.ended &&
      file.state != FileState.removed &&
      !isSticker(file.name, file.size) &&
      _pictures.contains(path.extension(file.name).toLowerCase());

  /// The user saw the conversation; the peer gets read receipts.
  Future<void> markRead(String peer) async {
    if (await store.readAll(peer)) {
      _history = await store.threads();
      notifyListeners();
      unawaited(_pump(peer));
    }
  }

  Future<void> renameContact(String peer, String name) async {
    await _contacts.saveRecord(peer, name);
    await reloadContacts();
  }

  /// Forgets a contact: it is disconnected and can no longer connect. The
  /// conversation stays until [clearHistory].
  Future<void> removeContact(String peer) async {
    _stickerPackRequests.removeWhere((request) => request.$1 == peer);
    await _contacts.remove(peer);
    final result = await _finishContactRemoval(peer);
    if (!result.stateCleaned || !result.listRefreshed) {
      throw StateError('Contact cleanup did not finish');
    }
  }

  Future<_ContactRemovalResult> _finishContactRemoval(String peer) async {
    var stateCleaned = true;
    var listRefreshed = true;
    _records = [
      for (final record in _records)
        if (record.fingerprint != peer) record,
    ];
    _profiles.remove(peer);
    _choices
      ..muted.remove(peer)
      ..verified.remove(peer)
      ..asked.remove(peer)
      ..restricted.remove(peer);
    try {
      await _choices.save();
    } catch (_) {
      stateCleaned = false;
    }
    try {
      await _shown.save(peer, const UserProfile());
    } catch (_) {
      stateCleaned = false;
    }
    try {
      await wallpapers.forget(peer);
    } catch (_) {
      stateCleaned = false;
    }
    try {
      await stickers.forget(peer);
    } catch (_) {
      stateCleaned = false;
    }
    try {
      await reloadContacts();
    } catch (_) {
      listRefreshed = false;
      _history = await store.threads().catchError((_) => _history);
      notifyListeners();
    }
    return _ContactRemovalResult(
      stateCleaned: stateCleaned,
      listRefreshed: listRefreshed,
    );
  }

  Future<bool> _removeFile(
    String peer,
    PeerFile file, {
    required bool outgoing,
  }) async {
    final pending = switch (file.state) {
      FileState.waiting || FileState.offered || FileState.receiving => true,
      FileState.ready ||
      FileState.ended ||
      FileState.removed ||
      FileState.viewed => false,
    };
    try {
      await (pending
          ? engine.cancelFile(peer, file.meta, outgoing: outgoing)
          : engine.deleteFile(peer, file.meta, outgoing: outgoing));
      return true;
    } on EngineFailure {
      // An offline peer is told when it offers or asks again.
      return false;
    }
  }

  Future<HistoryClearResult> clearHistoryResult(String peer) async {
    _stickerPackRequests.removeWhere((request) => request.$1 == peer);
    var attachmentsCleaned = true;
    for (final message in await store.files(peer)) {
      final file = message.file;
      if (file == null) continue;
      try {
        attachmentsCleaned =
            await _removeFile(peer, file, outgoing: message.outgoing) &&
            attachmentsCleaned;
      } catch (_) {
        attachmentsCleaned = false;
      }
    }
    _files.remove(peer)?.reset();
    await store.clear(peer);
    _history = await store.threads().catchError((_) {
      return [
        for (final thread in _history)
          if (thread.peer != peer) thread,
      ];
    });
    if (!_closed && !_changes.isClosed) _changes.add(peer);
    notifyListeners();
    if (!_closed) unawaited(_pump(peer));
    return HistoryClearResult(
      historyCleared: true,
      attachmentsCleaned: attachmentsCleaned,
      listRefreshed: true,
    );
  }

  Future<void> clearHistory(String peer) async {
    final result = await clearHistoryResult(peer);
    if (!result.complete) {
      throw HistoryClearException(
        StateError('Some local cleanup failed'),
        result,
      );
    }
  }

  /// Removes the contact and its local conversation, then refreshes the list.
  Future<ChatDeletionResult> deleteChat(String peer) async {
    late final HistoryClearResult history;
    try {
      history = await clearHistoryResult(peer);
    } catch (error) {
      throw ChatDeletionException(error, historyCleared: false);
    }
    try {
      await _contacts.remove(peer);
    } catch (error) {
      throw ChatDeletionException(
        error,
        historyCleared: history.historyCleared,
      );
    }
    _records = [
      for (final record in _records)
        if (record.fingerprint != peer) record,
    ];
    _profiles.remove(peer);
    notifyListeners();
    late final _ContactRemovalResult contactRemoval;
    try {
      contactRemoval = await _finishContactRemoval(peer);
    } catch (error) {
      throw ChatDeletionException(
        error,
        historyCleared: history.historyCleared,
        contactRemoved: true,
      );
    }
    return ChatDeletionResult(
      historyCleared: history.historyCleared,
      contactRemoved: true,
      attachmentsCleaned: history.attachmentsCleaned,
      contactStateCleaned: contactRemoval.stateCleaned,
      listRefreshed: history.listRefreshed && contactRemoval.listRefreshed,
    );
  }

  HubFiles files(String peer) => _files.putIfAbsent(
    peer,
    () => HubFiles(engine, peer, () => _fileErrors.add(peer)),
  );

  /// Encrypts [source] into the store and offers it to [peer]. The caller may
  /// remove [source] afterwards.
  Future<void> sendFile(
    String peer,
    String source,
    String name, {
    String caption = '',
    bool oneTime = false,
  }) => _enqueueFile(
    peer,
    (id) => engine.prepareFile(
      source,
      name,
      id,
      caption: caption,
      oneTime: oneTime,
    ),
  );

  /// Sends a file made in the engine's memory, and lets go of it.
  Future<void> sendDraft(
    String peer,
    int draft,
    String name, {
    String caption = '',
    bool oneTime = false,
  }) async {
    try {
      await _enqueueFile(
        peer,
        (id) => engine.prepareDraft(
          draft,
          name,
          id,
          caption: caption,
          oneTime: oneTime,
        ),
      );
    } finally {
      await engine.closeMedia(draft);
    }
  }

  /// Sends files that belong together.
  Future<void> sendAlbum(
    String peer,
    AlbumDraft draft, {
    bool oneTime = false,
  }) async {
    final album = PeerMessageStore.newId();
    final count = draft.items.length;
    for (final (index, item) in draft.items.indexed) {
      final caption = index == 0 ? draft.caption : '';
      final place = count < 2 ? null : (id: album, index: index, count: count);
      // Both clients name the parts of an album like this.
      final id = count < 2 ? album : '${album}_$index';
      final png = item.png;
      if (png == null) {
        await _enqueueFile(
          peer,
          (id) => engine.prepareFile(
            item.file.path,
            item.file.name,
            id,
            caption: caption,
            album: place,
            oneTime: oneTime,
          ),
          id: id,
        );
        continue;
      }
      final photo = await engine.encodePicture(png, PictureFormat.photo);
      await _enqueueFile(
        peer,
        (id) => engine.prepareData(
          photo,
          '${path.basenameWithoutExtension(item.file.name)}.jpg',
          id,
          caption: caption,
          album: place,
          oneTime: oneTime,
        ),
        id: id,
      );
    }
  }

  Future<void> _enqueueFile(
    String peer,
    Future<String> Function(String id) prepare, {
    String? id,
  }) async {
    id ??= PeerMessageStore.newId();
    final meta = await prepare(id);
    // Before the file is queued: the offer carries it.
    if (!((jsonDecode(meta) as Map)['view_once'] == true)) {
      await previews.make(peer, meta);
    }
    try {
      await store.enqueueFile(peer, id, meta);
    } catch (_) {
      await engine.deleteFile(peer, meta, outgoing: true);
      rethrow;
    }
    await _changed(peer);
  }

  Future<void> acceptFile(String peer, PeerMessage message) async {
    final file = message.file;
    if (file == null) return;
    try {
      await engine.acceptFile(peer, file.meta);
    } on EngineFailure catch (failure) {
      // Asked for when one of the others is complete.
      if (failure.code != 'busy') rethrow;
    }
    await store.setFileState(
      peer,
      message.id,
      FileState.receiving,
      outgoing: false,
      from: [FileState.offered],
    );
    await _changed(peer);
  }

  /// Declines an offered file or stops a transfer.
  Future<void> cancelFile(String peer, PeerMessage message) async {
    final file = message.file;
    if (file == null) return;
    try {
      await engine.cancelFile(peer, file.meta, outgoing: message.outgoing);
    } on EngineFailure catch (failure) {
      // The peer learns it from the answer to its next offer.
      if (failure.code != 'offline') rethrow;
    }
    await store.setFileState(
      peer,
      message.id,
      FileState.ended,
      outgoing: message.outgoing,
      from: [FileState.waiting, FileState.offered, FileState.receiving],
    );
    _progress.remove((peer, message.id));
    await _changed(peer);
  }

  Future<void> exportFile(
    String peer,
    PeerMessage message,
    String destination,
  ) {
    if (message.file?.oneTime == true) {
      throw const PeerFailure('oneTime');
    }
    return engine.exportFile(
      peer,
      message.file!.meta,
      destination,
      outgoing: message.outgoing,
    );
  }

  /// Opens an incoming one-time image or video after consuming it in history.
  Future<int?> consumeOneTimeMedia(String peer, PeerMessage message) async {
    final file = message.file;
    if (file == null ||
        !file.oneTime ||
        message.outgoing ||
        file.state != FileState.ready ||
        !await store.consumeOneTime(peer, message.id)) {
      return null;
    }
    previews.forgetOneTime(peer, file.meta, outgoing: false);
    await _changed(peer);
    try {
      final handle = await engine.openOneTimeMedia(peer, file.meta);
      await _changed(peer);
      return handle;
    } catch (_) {
      await store.queueViewedMedia(peer, message.id);
      await engine.deleteFile(peer, file.meta, outgoing: false);
      await _changed(peer);
      rethrow;
    }
  }

  Future<void> finishOneTimeMedia(String peer, PeerMessage message) async {
    final file = message.file;
    if (file == null ||
        !await store.isOneTime(peer, message.id) ||
        !await store.isViewed(peer, message.id)) {
      return;
    }
    await store.queueViewedMedia(peer, message.id);
    try {
      await engine.deleteFile(peer, file.meta, outgoing: false);
    } on EngineFailure {
      // The viewed state remains a tombstone; retry cleanup on the next open.
    }
    await _changed(peer);
  }

  Future<Uint8List> readOneTimePicture(String peer, PeerMessage message) async {
    final file = message.file;
    if (file == null || file.size > 8 * 1024 * 1024) {
      throw const PeerFailure('media');
    }
    if (message.outgoing ||
        !await store.isOneTime(peer, message.id) ||
        !await store.isViewed(peer, message.id)) {
      throw const PeerFailure('media');
    }
    final data = await engine.readOneTimeFile(peer, file.meta);
    if (data.length != file.size) throw const PeerFailure('media');
    return data;
  }

  Future<bool> identityHistoryWarning(String peer) async {
    final records = await _contacts.records();
    final current = records
        .where((record) => record.fingerprint == peer)
        .firstOrNull;
    if (current == null || current.endpoints.isEmpty) return false;
    final endpoints = current.endpoints.toSet();
    final changed = records.any(
      (record) =>
          record.fingerprint != peer &&
          record.endpoints.any(endpoints.contains),
    );
    return changed;
  }

  /// Transferred share of a running file, or null.
  double? fileProgress(String peer, String id) => _progress[(peer, id)];
  final _progress = <(String, String), double>{};

  late final _shown = UserProfileStore(profile);
  final _profiles = <String, UserProfile>{};
  UserProfile _ownProfile = const UserProfile();

  UserProfile get ownProfile => _ownProfile;

  /// What [peer] shows about itself.
  UserProfile shownProfile(String peer) =>
      _profiles[peer] ?? const UserProfile();

  /// With a picture of a few kilobytes: it goes to every contact.
  Future<UserProfile> _lightProfile(UserProfile profile) async {
    final avatar = profile.avatar;
    if (avatar == null || avatar.isEmpty || avatar[0] != 0x89) return profile;
    try {
      final photo = await engine.encodePicture(avatar, PictureFormat.photo);
      return photo.length < avatar.length
          ? profile.copyWith(avatar: () => photo)
          : profile;
    } on EngineFailure {
      return profile;
    }
  }

  Future<void> saveOwnProfile(UserProfile chosen) async {
    final profile = await _lightProfile(chosen);
    await engine.setProfile(profile);
    await _shown.save(null, profile);
    _ownProfile = profile;
    notifyListeners();
    await _applyDiscoverable();
  }

  /// Emits a peer whose file transfer failed.
  Stream<String> get fileErrors => _fileErrors.stream;
  final _fileErrors = StreamController<String>.broadcast();

  /// Complete files of the chats with contacts, by kind.
  Future<Map<ChatFileKind, ChatFileCount>> chatFiles() async {
    final found = <ChatFileKind, ChatFileCount>{};
    for (final (peer: _, :message) in await store.readyFiles()) {
      final file = message.file!;
      final kind = chatFileKind(file);
      if (kind == null) continue;
      final was = found[kind] ?? (count: 0, bytes: 0);
      found[kind] = (count: was.count + 1, bytes: was.bytes + file.size);
    }
    return found;
  }

  /// Removes the complete files of [kind] from this device to free space.
  /// The messages stay and say so. Returns the bytes freed.
  Future<int> removeChatFiles(ChatFileKind kind) async {
    var freed = 0;
    final changed = <String>{};
    for (final (:peer, :message) in await store.readyFiles()) {
      final file = message.file!;
      if (chatFileKind(file) != kind) continue;
      final moved = await store.setFileState(
        peer,
        message.id,
        FileState.removed,
        outgoing: message.outgoing,
        from: const [FileState.ready],
      );
      if (!moved) continue;
      try {
        await engine.deleteFile(peer, file.meta, outgoing: message.outgoing);
      } on EngineFailure {
        // Already gone.
      }
      freed += file.size;
      changed.add(peer);
    }
    for (final peer in changed) {
      await _changed(peer);
    }
    return freed;
  }

  Future<void> _changed(String peer) async {
    if (_closed) return;
    _history = await store.threads();
    _changes.add(peer);
    notifyListeners();
    unawaited(_pump(peer));
  }

  Future<void> setTyping(String peer, bool typing) async {
    try {
      await engine.setTyping(peer, typing);
    } on EngineFailure {
      // Typing is best effort while the peer is offline.
    }
  }

  /// The loopback UDP relay of a running Yggdrasil route, for UDP trackers.
  String udpRelay(PeerRoute route) => _routes[route]?.udpRelay ?? '';

  /// The overlay route of a saved contact, or null for Direct or unknown.
  PeerRoute? contactRoute(String peer) {
    final record = _records.where((r) => r.fingerprint == peer).firstOrNull;
    if (record == null) return null;
    final route = _only(record) ?? _route(record.route);
    return route == PeerRoute.direct ? null : route;
  }

  /// Allows a fingerprint the user verified and dials it over [route].
  Future<void> pair(PeerRoute route, String peer, String endpoint) async {
    await setBlocked(peer, false);
    await engine.allowPairing(peer);
    await engine.connect(peer, route, endpoint);
  }

  Future<void> saveContact(
    String peer,
    String name, {
    PeerRoute? route,
    List<String> endpoints = const [],
  }) async {
    await setBlocked(peer, false);
    final known = engine.peer(peer);
    await _contacts.saveRecord(
      peer,
      name,
      route: (route ?? known?.route)?.name,
      endpoints: [...endpoints, ...?known?.endpoints],
    );
    await reloadContacts();
  }

  /// Retries every disconnected contact, for example after resuming.
  Future<void> nudge() async {
    for (final route in _routes.values.toList()) {
      unawaited(route.poller?.refresh());
    }
    try {
      await engine.nudge();
    } on EngineFailure {
      // The engine reports its own state through presence.
    }
  }

  /// Retries contacts at once when the local addresses change, instead of
  /// waiting out a delay that grew while the network was gone.
  Future<void> _watchNetwork() async {
    final Set<String> addresses;
    try {
      addresses = (await localAddresses()).toSet();
    } catch (_) {
      return;
    }
    final changed = networkAppeared(_addresses, addresses);
    _addresses = addresses;
    if (changed && !_closed) await nudge();
    await _watchMapping();
    await _watchLookup();
    await _publishAddresses();
  }

  void _onEngineChange() {
    if (_closed) return;
    final online = {
      for (final entry in engine.peers.entries)
        if (entry.value.presence == PeerPresence.online) entry.key,
    };
    for (final peer in _wasOnline.difference(online)) {
      if (_files[peer] case final files?) {
        files.update(files.incoming, files.outgoing, online: false);
      }
    }
    for (final peer in online.difference(_wasOnline)) {
      unawaited(_pump(peer));
      unawaited(_restoreUnopenedText(peer));
      unawaited(_continueFiles(peer));
      // It is sent once, and this device may have lost it.
      if (shownProfile(peer).isEmpty &&
          _records.any((record) => record.fingerprint == peer)) {
        unawaited(engine.requestProfile(peer).catchError((Object _) {}));
      }
    }
    _wasOnline
      ..clear()
      ..addAll(online);
    notifyListeners();
  }

  Future<void> _onEvent(EngineEvent event) async {
    // What was on its way when the user blocked the peer.
    if (_closed || event is! GroupEvent && isBlocked(event.peer)) return;
    try {
      switch (event) {
        case IncomingMessage(
          :final peer,
          :final id?,
          :final text,
          :final replyTo,
          :final replyText,
          :final oneTime,
        ):
          PeerMessage? stored;
          try {
            stored = await store.receive(
              peer,
              id,
              text,
              reply: replyTo == null ? null : (id: replyTo, text: replyText),
              oneTime: oneTime,
            );
          } on PeerFailure catch (failure) {
            // A different body under a known ID is never acknowledged.
            if (failure.code == 'conflictingMessage') return;
            rethrow;
          }
          // Acknowledge after the commit, also for a repeated copy whose
          // earlier receipt was lost.
          unawaited(engine.sendReceipt(peer, id).catchError((Object _) {}));
          if (stored != null) {
            _history = await store.threads();
            _changes.add(peer);
            notifyListeners();
            if (!oneTime) onIncoming?.call(peer);
          }
        case IncomingMessage():
          // Legacy chat without an ID cannot be deduplicated or receipted.
          break;
        case IncomingReceipt(:final peer, :final id):
          if (await store.markDelivered(peer, id)) _changes.add(peer);
          unawaited(_pump(peer));
        case IncomingPin():
          if (await store.peerPinned(
            event.peer,
            event.id,
            outgoing: !event.theirs,
            version: event.version,
          )) {
            await _changed(event.peer);
          }
          if (event.control.isNotEmpty) {
            unawaited(
              engine
                  .sendControl(
                    event.peer,
                    ControlKind.pinAck,
                    control: event.control,
                  )
                  .catchError((Object _) {}),
            );
          }
        case IncomingControl():
          await _onControl(event);
        case FileEvent():
          await _onFile(event);
        case ForwardingChanged(:final peer, :final restricted):
          if (!_records.any((record) => record.fingerprint == peer)) return;
          restricted
              ? _choices.restricted.add(peer)
              : _choices.restricted.remove(peer);
          notifyListeners();
          await _choices.save();
        case VerificationReceived(:final peer, :final state):
          if (!_records.any((record) => record.fingerprint == peer)) return;
          await _notice(peer, switch (state) {
            VerificationState.request => noticeVerifyRequest,
            VerificationState.yes => noticeVerifyYes,
            VerificationState.no => noticeVerifyNo,
          }, outgoing: false);
          if (state == VerificationState.request) onIncoming?.call(peer);
        case WallpaperChanged(
          :final peer,
          :final meta,
          :final dim,
          :final blur,
        ):
          if (!_records.any((record) => record.fingerprint == peer)) return;
          await wallpapers.receive(peer, meta: meta, dim: dim, blur: blur);
        case GroupEvent():
          break; // see Groups
        case StickerPackAsked(:final peer, :final pack):
          if (!_records.any((record) => record.fingerprint == peer)) return;
          await _answerPack(peer, pack);
        case ProfileChanged(:final peer, profile: final shown):
          if (!_records.any((record) => record.fingerprint == peer)) return;
          final avatar = shown.avatar;
          final safe =
              avatar == null ||
                  await pictureFits(avatar, maxPixels: 16 * 1000 * 1000)
              ? shown
              : shown.copyWith(avatar: () => null);
          _profiles[peer] = safe;
          notifyListeners();
          await _shown.save(peer, safe);
        case RequestChanged(:final peer, :final open, :final route):
          if (_records.any((record) => record.fingerprint == peer)) return;
          if (open) {
            _requests[peer] = route ?? PeerRoute.direct;
            unawaited(_loadStated(peer));
          } else {
            _requests.remove(peer);
            _stated.remove(peer);
          }
          notifyListeners();
        case FilesChanged(:final peer, :final incoming, :final outgoing):
          if (_files.containsKey(peer) ||
              incoming != null ||
              outgoing != null) {
            files(peer).update(
              incoming,
              outgoing,
              online: engine.peer(peer)?.presence == PeerPresence.online,
            );
            if (incoming?.phase == AttachmentPhase.offered) {
              onIncoming?.call(peer);
            }
            notifyListeners();
          }
        case EndpointsChanged(:final peer, :final route, :final endpoints):
          // A peer that is not a contact yet is saved by [saveContact].
          if (_records.any((record) => record.fingerprint == peer)) {
            await _contacts.saveEndpoints(peer, route.name, endpoints);
            _records = await _contacts.records();
          }
      }
    } catch (_) {
      // A failed write leaves the message unacknowledged; the sender repeats it.
    }
  }

  /// Asks for the rest of accepted files. A sender that gave up refuses.
  Future<void> _continueFiles(String peer) async {
    try {
      for (final message in await store.receivingFiles(peer)) {
        await engine.acceptFile(peer, message.file!.meta);
      }
    } catch (_) {
      // Repeated with the next session.
    }
  }

  Future<void> _onFile(FileEvent event) async {
    final FileEvent(:peer, :id) = event;
    switch (event.kind) {
      case FileEventKind.offer:
        final requestedPack = _requestedStickerPack(peer, event.meta);
        final automatic =
            event.consent &&
            (requestedPack ||
                isUnaskedOffer(
                  event.meta,
                  limitMiB: _records.any((r) => r.fingerprint == peer)
                      ? autoReceiveMiB
                      : 0,
                ));
        final (:message, :fresh) = await store.receiveFile(
          peer,
          id,
          event.meta,
          event.consent && !automatic ? FileState.offered : FileState.receiving,
        );
        if (fresh) {
          if (automatic) {
            unawaited(
              engine.acceptFile(peer, event.meta).catchError((Object _) {}),
            );
          }
          await _changed(peer);
          onIncoming?.call(peer);
          return;
        }
        switch (message?.file?.state) {
          case FileState.receiving:
            if (event.consent) {
              unawaited(
                engine.acceptFile(peer, event.meta).catchError((Object _) {}),
              );
            }
          case FileState.ready || FileState.removed || FileState.viewed:
            // Received once; removed here later to free space.
            unawaited(engine.sendReceipt(peer, id).catchError((Object _) {}));
          case null || FileState.ended:
            // Declined, deleted, or not the file it claims to be.
            unawaited(
              engine
                  .cancelFile(peer, event.meta, outgoing: false)
                  .catchError((Object _) {}),
            );
          case FileState.offered || FileState.waiting:
            break;
        }
      case FileEventKind.progress:
        if (event.total > 0) {
          _progress[(peer, id)] = event.done / event.total;
          notifyListeners();
        }
      case FileEventKind.done:
        _progress.remove((peer, id));
        if (event.incoming == true) {
          await store.setFileState(
            peer,
            id,
            FileState.ready,
            outgoing: false,
            from: [FileState.offered, FileState.receiving],
          );
          unawaited(engine.sendReceipt(peer, id).catchError((Object _) {}));
          unawaited(_continueFiles(peer));
        } else {
          await store.markDelivered(peer, id);
        }
        await _changed(peer);
      case FileEventKind.wanted:
        final message = await store.message(peer, id, outgoing: true);
        if (message?.file?.state == FileState.waiting) {
          unawaited(_pump(peer));
        } else {
          unawaited(engine.refuseFile(peer, id).catchError((Object _) {}));
        }
      case FileEventKind.ended:
        _progress.remove((peer, id));
        for (final outgoing in [false, true]) {
          if (event.incoming == outgoing) continue;
          final message = await store.message(peer, id, outgoing: outgoing);
          final moved = await store.setFileState(
            peer,
            id,
            FileState.ended,
            outgoing: outgoing,
            from: [FileState.waiting, FileState.offered, FileState.receiving],
          );
          if (moved && message?.file != null) {
            await engine
                .deleteFile(peer, message!.file!.meta, outgoing: outgoing)
                .catchError((Object _) {});
          }
        }
        await _changed(peer);
        unawaited(_continueFiles(peer));
    }
  }

  Future<void> _onControl(IncomingControl event) async {
    final IncomingControl(:peer, :id, :text, :control) = event;
    var changed = false;
    switch (event.kind) {
      case ControlKind.ack:
        await store.removeControl(peer, control);
        return;
      case ControlKind.read:
        final consumed = await store.peerReadOneTimeText(peer, id);
        final changed = consumed || await store.markRead(peer, id);
        if (changed) {
          _history = await store.threads();
          _changes.add(peer);
          notifyListeners();
        }
        if (control.isNotEmpty) {
          unawaited(
            engine
                .sendControl(peer, ControlKind.ack, control: control)
                .catchError((Object _) {}),
          );
        }
        return;
      // Only the author changes a message: these look for incoming ones.
      case ControlKind.edit:
        changed = await store.edit(peer, id, text, outgoing: false);
      case ControlKind.delete:
        if (control == 'expire:$id') {
          final message = await store.message(peer, id, outgoing: true);
          if (message?.file?.oneTime == true) {
            changed = await store.peerViewedMedia(peer, id);
            if (changed) {
              previews.forgetOneTime(peer, message!.file!.meta, outgoing: true);
              await _removeFile(peer, message.file!, outgoing: true);
            }
          } else {
            changed = await store.expirePeerText(peer, id);
          }
          break;
        }
        final message = await store.message(peer, id, outgoing: false);
        changed = await store.delete(peer, id, outgoing: false);
        if (changed && message?.file != null) {
          await _removeFile(peer, message!.file!, outgoing: false);
        }
      case ControlKind.reaction:
        changed = await store.react(peer, id, text, mine: false);
      case ControlKind.unreact:
        changed = await store.unreact(peer, id, text, mine: false);
      case ControlKind.pin || ControlKind.unpin || ControlKind.pinAck:
        return;
    }
    if (control.isNotEmpty) {
      unawaited(
        engine
            .sendControl(peer, ControlKind.ack, control: control)
            .catchError((Object _) {}),
      );
    }
    if (changed) await _changed(peer);
  }

  Future<void> _pumpControls(String peer) async {
    for (final control in await store.controls(peer)) {
      if (_closed) return;
      if (control.kind == 'pin') {
        if (!await _sendPin(peer, control)) return;
        continue;
      }
      final kind = control.kind == 'expire'
          ? ControlKind.delete
          : ControlKind.values.asNameMap()[control.kind];
      var text = '';
      if (kind == ControlKind.edit) {
        text =
            (await store.message(
              peer,
              control.messageId,
              outgoing: control.outgoing,
            ))?.text ??
            '';
      } else if (kind == ControlKind.reaction || kind == ControlKind.unreact) {
        text = control.id.substring(
          '${control.kind}:${control.messageId}:'.length,
        );
      }
      if (kind == null || kind == ControlKind.edit && text.isEmpty) {
        await store.removeControl(peer, control.id);
        continue;
      }
      try {
        final confirmed =
            kind == ControlKind.edit ||
            kind == ControlKind.delete ||
            kind == ControlKind.read;
        await engine.sendControl(
          peer,
          kind,
          id: control.messageId,
          text: text,
          control: kind == ControlKind.reaction || kind == ControlKind.unreact
              ? ''
              : control.id,
        );
        if (!confirmed ||
            control.kind != 'expire' && control.tries + 1 >= _maxControlTries) {
          await store.removeControl(peer, control.id);
        } else {
          await store.controlSent(peer, control.id);
        }
      } on EngineFailure catch (failure) {
        if (failure.code != 'text') return;
        // Never sendable, for example an ID the peer's client cannot read.
        await store.removeControl(peer, control.id);
      }
    }
  }

  /// Sends the current pin; false when the peer is offline.
  Future<bool> _sendPin(String peer, PeerControl control) async {
    final (:message, :version) = await store.pinned(peer);
    try {
      await engine.sendControl(
        peer,
        message == null ? ControlKind.unpin : ControlKind.pin,
        id: message?.id ?? '',
        text: message?.text ?? '',
        control: control.id,
        version: version,
        own: message?.outgoing ?? false,
      );
    } on EngineFailure catch (failure) {
      if (failure.code != 'text') return false;
      await store.removeControl(peer, control.id);
      return true;
    }
    if (control.tries + 1 >= _maxControlTries) {
      await store.removeControl(peer, control.id);
    } else {
      await store.controlSent(peer, control.id);
    }
    return true;
  }

  void _pumpAll() {
    for (final entry in engine.peers.entries) {
      if (entry.value.presence == PeerPresence.online) {
        unawaited(_pump(entry.key));
      }
    }
  }

  /// Sends up to [_window] undelivered messages to an online peer, oldest
  /// first, without waiting for receipts between them.
  Future<void> _pump(String peer) async {
    if (_closed ||
        engine.peer(peer)?.presence != PeerPresence.online ||
        !_pumping.add(peer)) {
      return;
    }
    try {
      for (final message in await store.pending(peer, limit: _window)) {
        if (_closed) return;
        try {
          await engine.sendMessage(
            peer,
            message.id,
            message.text,
            replyTo: message.reply?.id,
            replyText: message.reply?.text,
            oneTime: message.oneTime,
          );
        } on EngineFailure {
          return; // Offline again; the next reconnect resumes.
        }
      }
      for (final message in await store.pendingFiles(peer)) {
        if (_closed) return;
        try {
          await engine.sendFile(peer, message.file!.meta);
        } on EngineFailure catch (failure) {
          if (failure.code != 'file') return;
        }
      }
      await _pumpControls(peer);
      await wallpapers.pump(peer);
    } catch (_) {
      // History errors leave the queue intact for the next attempt.
    } finally {
      _pumping.remove(peer);
    }
  }

  static PeerRoute? _route(String name) =>
      PeerRoute.values.where((route) => route.name == name).firstOrNull;

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    voice.clearTranscripts();
    ShownPictures.clear();
    updates.close();
    _resend?.cancel();
    for (final timer in _textExpiry.values) {
      timer.cancel();
    }
    _textExpiry.clear();
    for (final route in _routes.values) {
      route.poller?.close();
    }
    for (final MapEntry(key: route, value: overlay) in _routes.entries) {
      try {
        await overlay.handle?.close();
        if (Platform.isAndroid) {
          await _android.invokeMethod<void>('routeClose', {
            'route': route.name,
          });
        }
      } catch (_) {
        // The engine closes its listeners below in any case.
      }
    }
    _routes.clear();
    await _routeWrites.catchError((Object _) {});
    await voice.stop();
    await traffic.close();
    groups.close();
    await _events?.cancel();
    engine.removeListener(_onEngineChange);
    wallpapers.removeListener(_pumpAll);
    try {
      await engine.close();
    } finally {
      for (final files in _files.values) {
        files.reset();
      }
      await store.close();
      await _changes.close();
      await _fileErrors.close();
    }
  }

  @override
  void dispose() {
    unawaited(close());
    super.dispose();
  }
}

/// Texts of notices; they are shown in the language of the application.
const noticeWallpaperSet = 'wallpaper-set';
const noticeWallpaperRemoved = 'wallpaper-removed';
const noticeVerifyRequest = 'verify-request';
const noticeVerifyYes = 'verify-yes';
const noticeVerifyNo = 'verify-no';

/// Existing voice and sticker rules are independent of the optional file limit.
bool isUnaskedOffer(String meta, {int limitMiB = 0}) {
  final value = jsonDecode(meta) as Map;
  final name = value['file_name'] as String? ?? '';
  final size = (value['file_size'] as num).toInt();
  if (size <= 0) return false;
  return isSticker(name, size) ||
      isVoice(name, size) ||
      (MessengerHub.autoReceiveOptions.contains(limitMiB) &&
          size < limitMiB * 1024 * 1024);
}

/// Whether [now] has an address that [before] lacked. Losing an address or
/// the first observation is not a reason to dial.
bool networkAppeared(Set<String>? before, Set<String> now) =>
    before != null && now.difference(before).isNotEmpty;

/// What the user and contacts chose per contact, in the clear like the book.
class _ContactChoices {
  _ContactChoices(this._profile);

  final PreviewProfile _profile;

  int autoReceiveMiB = 0;

  bool linkPreviews = false;

  String? dictationLanguage;

  /// Contacts whose messages do not notify.
  final muted = <String>{};

  /// Peers that may not connect.
  final blocked = <String>{};

  /// Whether this user asked a contact not to forward. A lifted request stays
  /// recorded, so that a contact that was offline still learns of it.
  final asked = <String, bool>{};

  /// Contacts whose fingerprint the user compared.
  final verified = <String>{};

  /// Contacts that ask not to forward.
  final restricted = <String>{};
  Future<void> _saving = Future.value();

  Future<File> _file() async => File(
    path.join((await _profile.directory()).path, 'contact-choices.json'),
  );

  Future<void> load() async {
    try {
      final value = jsonDecode(await (await _file()).readAsString()) as Map;
      List<String> list(String key) => (value[key] as List? ?? const [])
          .cast<String>()
          .where(isPeerFingerprint)
          .toList();
      final limit = value['autoReceiveMiB'];
      if (limit is int && MessengerHub.autoReceiveOptions.contains(limit)) {
        autoReceiveMiB = limit;
      }
      linkPreviews = value['linkPreviews'] == true;
      dictationLanguage = value['dictationLanguage'] as String?;
      muted.addAll(list('muted'));
      blocked.addAll(list('blocked'));
      restricted.addAll(list('restricted'));
      verified.addAll(list('verified'));
      asked.addAll((value['asked'] as Map).cast<String, bool>());
    } catch (_) {
      // Nothing chosen.
    }
  }

  /// Saves in order of calls.
  Future<void> save() =>
      _saving = _saving.catchError((Object _) {}).then((_) async {
        final text = jsonEncode({
          'autoReceiveMiB': autoReceiveMiB,
          'linkPreviews': linkPreviews,
          'dictationLanguage': ?dictationLanguage,
          'muted': [...muted],
          'blocked': [...blocked],
          'restricted': [...restricted],
          'verified': [...verified],
          'asked': asked,
        });
        final file = await _file();
        final tmp = File('${file.path}.tmp');
        await tmp.writeAsString(text, flush: true);
        await tmp.rename(file.path);
      });
}

/// An overlay route owned by the hub.
class _OverlayRoute {
  _OverlayRoute(this.meshPeer);

  final String meshPeer;
  RouteHandle? handle; // Windows process
  RoutePoller? poller;
  bool vpn = false; // a network of the whole system
  List<String>? bridges; // of Tor, once it is known which
  RouteStatus status = routeState().status;
  String proxy = '';
  String udpRelay = '';
}
