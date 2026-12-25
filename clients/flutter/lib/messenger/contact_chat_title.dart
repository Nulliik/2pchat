import 'package:material_ui/material_ui.dart';

import '../engine/engine_service.dart';
import '../l10n/app_localizations.dart';
import '../peer/peer_route_labels.dart';
import '../peer/peer_routes.dart';
import 'messenger_hub.dart';
import 'presence_text.dart';
import 'profile_dialog.dart';

class ContactChatTitle extends StatelessWidget {
  const ContactChatTitle({
    super.key,
    required this.title,
    required this.onTap,
    this.thread,
    this.missing,
    this.route,
  });

  final String title;
  final VoidCallback onTap;
  final HubThread? thread;

  /// The only route to the contact, if it does not run.
  final PeerRoute? missing;

  /// What the session with the contact goes over, shown while it is online.
  final PeerRoute? route;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final presence = thread?.shownPresence ?? PeerPresence.offline;
    final typing = thread?.typing ?? false;
    final strings = AppLocalizations.of(context);
    return Tooltip(
      message: strings.contactDetails,
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: onTap,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 48),
          child: Row(
            children: [
              PresenceDot(
                presence: presence,
                child: ProfileAvatar(
                  name: title,
                  avatar: thread?.profile.avatar,
                  radius: 16,
                ),
              ),
              const SizedBox(width: 8),
              Flexible(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Flexible(
                          child: Text(
                            title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        if (thread?.verified ?? false) ...[
                          const SizedBox(width: 4),
                          Icon(
                            Icons.verified_rounded,
                            size: 16,
                            color: colors.primary,
                            semanticLabel: strings.verified,
                          ),
                        ],
                      ],
                    ),
                    Text(
                      switch (missing) {
                        final route? when presence != PeerPresence.online =>
                          strings.contactRouteMissing(
                            peerRouteLabel(strings, route),
                          ),
                        _ => presenceText(
                          context,
                          presence: presence,
                          typing: typing,
                          lastSeen: thread?.lastSeen,
                          route: route,
                        ),
                      },
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: typing && presence == PeerPresence.online
                            ? colors.primary
                            : colors.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
