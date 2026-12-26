import 'package:material_ui/material_ui.dart';

import '../engine/engine_service.dart';
import '../media/media_image.dart';
import 'messenger_hub.dart';
import 'shared_items.dart';

/// What the page of the first link in a message says about itself. Takes no
/// room until that is known, or if the user did not turn it on.
class LinkCard extends StatefulWidget {
  const LinkCard({
    super.key,
    required this.hub,
    required this.address,
    this.torOnly = false,
  });

  /// The card of a message with [text], or null if it has none.
  static Widget? of(MessengerHub hub, String text, {bool torOnly = false}) {
    if (!hub.linkPreviews) return null;
    final address = webLinks(text)
        .where((link) => link.toLowerCase().startsWith('https:'))
        .firstOrNull;
    return address == null
        ? null
        : LinkCard(
            key: ValueKey('link-$address'),
            hub: hub,
            address: address,
            torOnly: torOnly,
          );
  }

  final MessengerHub hub;
  final String address;
  final bool torOnly;

  @override
  State<LinkCard> createState() => _LinkCardState();
}

class _LinkCardState extends State<LinkCard> {
  late final _page = widget.hub.linkPreview(
    widget.address,
    torOnly: widget.torOnly,
  );

  @override
  Widget build(BuildContext context) => FutureBuilder<LinkPreview?>(
    future: _page,
    builder: (context, snapshot) {
      final page = snapshot.data;
      if (page == null) return const SizedBox.shrink();
      final theme = Theme.of(context);
      final muted = theme.textTheme.bodySmall?.copyWith(
        color: theme.colorScheme.onSurfaceVariant,
      );
      return Container(
        margin: const EdgeInsets.only(top: 6),
        constraints: const BoxConstraints(maxWidth: 360),
        clipBehavior: Clip.antiAlias,
        decoration: BoxDecoration(
          color: theme.colorScheme.surfaceContainerHigh,
          borderRadius: BorderRadius.circular(12),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            if (page.picture case final picture?)
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 180),
                child: MediaImage(
                  picture,
                  fit: BoxFit.cover,
                  excludeFromSemantics: true,
                  errorBuilder: (_, _, _) => const SizedBox.shrink(),
                ),
              ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    page.site,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: muted,
                  ),
                  if (page.title.isNotEmpty)
                    Text(
                      page.title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.titleSmall?.copyWith(
                        color: theme.colorScheme.onSurface,
                      ),
                    ),
                  if (page.text.isNotEmpty)
                    Text(
                      page.text,
                      maxLines: 3,
                      overflow: TextOverflow.ellipsis,
                      style: muted,
                    ),
                ],
              ),
            ),
          ],
        ),
      );
    },
  );
}
