import '../l10n/app_localizations.dart';
import 'peer_routes.dart';

String peerRouteLabel(AppLocalizations strings, PeerRoute route) =>
    switch (route) {
      PeerRoute.direct => strings.peerDirect,
      PeerRoute.yggdrasil => 'Yggdrasil',
      PeerRoute.tor => 'Tor',
    };

String? torBootstrapLabel(AppLocalizations strings, String? issue) =>
    switch (issue) {
      'handshake' => strings.peerTorHandshake,
      'network' || 'timeout' || 'refused' => strings.peerTorNetwork,
      'clock' => strings.peerTorClock,
      'bootstrap' => strings.peerTorBootstrap,
      _ => null,
    };
