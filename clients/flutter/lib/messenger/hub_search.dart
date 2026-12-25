import '../engine/engine_service.dart';
import '../peer/bittorrent_search_panel.dart';
import '../peer/native_peer_api.dart';
import '../peer/peer_routes.dart';
import 'messenger_hub.dart';

/// Tracker and DHT search on the engine's listener for one route, in the
/// shape the existing search panel uses.
class HubBitTorrentSearch implements BitTorrentSearch {
  HubBitTorrentSearch(this._hub, this._route);

  final MessengerHub _hub;
  final PeerRoute _route;
  int _searchId = 0;
  bool _busy = false;

  @override
  PeerRoute? get activeRoute => _route;

  @override
  bool get busy => _busy;

  String get _local =>
      _route == PeerRoute.direct ? '' : _hub.routeStatus(_route)?.endpoint ?? '';

  @override
  Future<BitTorrentResults> findTrackers(
    List<String> trackers,
    String name,
    String code,
  ) => _run(
    (id) => _hub.engine.findTrackers(
      _route,
      trackers,
      name,
      code,
      local: _local,
      udpRelay: _hub.udpRelay(_route),
      searchId: id,
    ),
  );

  @override
  Future<BitTorrentResults> findDht(String bootstrap, String name, String code) =>
      _run(
        (id) => _hub.engine.findDht(
          bootstrap,
          name,
          code,
          local: _local,
          searchId: id,
        ),
      );

  @override
  Future<void> stopBitTorrentSearch() async {
    final id = _searchId++;
    if (id == 0) return;
    try {
      await _hub.engine.stopFind(_route, id);
    } on EngineFailure {
      // The route may have stopped; its searches ended with it.
    }
  }

  /// Finds name#code and connects to the device that has the code. Returns
  /// its fingerprint.
  Future<String> findAddress(String name, String code) async {
    if (_route == PeerRoute.direct && _hub.hidesAddress) {
      throw const PeerFailure('addressHidden');
    }
    final id = ++_searchId;
    _busy = true;
    try {
      return await _hub.engine.findAddress(
        _route,
        _hub.network.trackers(_route),
        name,
        code,
        local: _local,
        udpRelay: _hub.udpRelay(_route),
        searchId: id,
      );
    } on EngineFailure catch (failure) {
      throw PeerFailure(failure.code);
    } finally {
      _busy = false;
    }
  }

  Future<BitTorrentResults> _run(
    Future<Map<String, Object?>> Function(int id) search,
  ) async {
    // A search tells everyone asked where this device is.
    if (_route == PeerRoute.direct && _hub.hidesAddress) {
      throw const PeerFailure('addressHidden');
    }
    final id = ++_searchId;
    _busy = true;
    try {
      final result = await search(id);
      return (
        peers: (result['peers'] as List?)?.cast<String>() ?? const [],
        responded: (result['responded'] as num?)?.toInt() ?? 0,
        total: (result['total'] as num?)?.toInt(),
        announced: (result['announced'] as num?)?.toInt(),
      );
    } on EngineFailure catch (failure) {
      throw PeerFailure(failure.code);
    } finally {
      _busy = false;
    }
  }
}
