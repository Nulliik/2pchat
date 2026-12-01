import 'dart:io';

enum PeerRoute { direct, yggdrasil, tor }

List<PeerRoute> get availablePeerRoutes =>
    Platform.isAndroid || Platform.isWindows ? PeerRoute.values : const [];

typedef RouteStatus = ({
  bool ready,
  bool failed,
  String? endpoint,
  int? meshPort,
  int? progress,
  String? bootstrapIssue,

  /// Nodes that Yggdrasil is connected to; null if not known.
  int? links,
});

/// A long-lived overlay key. [seed] is stored sealed; [key] is what the route's
/// process reads; [host] is the onion name for Tor.
typedef RouteKeyMaterial = ({String seed, String key, String host});

typedef RouteState = ({RouteStatus status, String proxy, String udpRelay});

RouteState routeState({
  bool ready = false,
  bool failed = false,
  String? endpoint,
  int? meshPort,
  int? progress,
  String? bootstrapIssue,
  int? links,
  String proxy = '',
  String udpRelay = '',
}) => (
  status: (
    ready: ready,
    failed: failed,
    endpoint: endpoint,
    meshPort: meshPort,
    progress: progress,
    bootstrapIssue: bootstrapIssue,
    links: links,
  ),
  proxy: proxy,
  udpRelay: udpRelay,
);

abstract interface class RouteHandle {
  RouteState get state;
  Future<void> close();
}
