import 'package:material_ui/material_ui.dart';

import '../engine/engine_service.dart';
import '../l10n/app_localizations.dart';
import '../peer/peer_routes.dart';

/// The status line for a peer: typing wins over presence. [route], when
/// given, says what the session goes over.
String presenceText(
  BuildContext context, {
  required PeerPresence presence,
  required bool typing,
  DateTime? lastSeen,
  PeerRoute? route,
}) {
  final strings = AppLocalizations.of(context);
  if (typing && presence == PeerPresence.online) return strings.typing;
  return switch (presence) {
    PeerPresence.online => switch (route) {
      PeerRoute.direct => strings.presenceOnlineDirect,
      PeerRoute.yggdrasil => strings.presenceOnlineMesh,
      PeerRoute.tor => strings.presenceOnlineTor,
      null => strings.presenceOnline,
    },
    PeerPresence.connecting => strings.presenceConnecting,
    PeerPresence.offline when lastSeen != null => strings.presenceLastSeen(
      MaterialLocalizations.of(context).formatTimeOfDay(
        TimeOfDay.fromDateTime(lastSeen.toLocal()),
        alwaysUse24HourFormat: MediaQuery.alwaysUse24HourFormatOf(context),
      ),
    ),
    PeerPresence.offline => strings.presenceOffline,
  };
}

/// A small dot on an avatar: green online, amber connecting, none offline.
class PresenceDot extends StatelessWidget {
  const PresenceDot({super.key, required this.presence, required this.child});

  final PeerPresence presence;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final color = switch (presence) {
      PeerPresence.online => Colors.green.shade600,
      PeerPresence.connecting => Colors.amber.shade700,
      PeerPresence.offline => null,
    };
    if (color == null) return child;
    return Stack(
      children: [
        child,
        PositionedDirectional(
          end: 0,
          bottom: 0,
          child: Container(
            width: 12,
            height: 12,
            decoration: BoxDecoration(
              color: color,
              shape: BoxShape.circle,
              border: Border.all(
                color: Theme.of(context).colorScheme.surfaceContainerLow,
                width: 2,
              ),
            ),
          ),
        ),
      ],
    );
  }
}
