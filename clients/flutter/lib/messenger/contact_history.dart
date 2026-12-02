import 'package:material_ui/material_ui.dart';

import '../l10n/app_localizations.dart';

class ContactHistory extends StatelessWidget {
  const ContactHistory({
    super.key,
    required this.controller,
    required this.itemCount,
    required this.itemBuilder,
    required this.hasMore,
    required this.onOlder,
    this.onLatest,
    this.unread = 0,
  });

  final ScrollController controller;
  final int itemCount;
  final IndexedWidgetBuilder itemBuilder;
  final bool hasMore;
  final VoidCallback? onOlder;
  final VoidCallback? onLatest;
  final int unread;

  @override
  Widget build(BuildContext context) {
    final strings = AppLocalizations.of(context);
    return Stack(
      children: [
        Positioned.fill(
          child: itemCount == 0
              ? Center(child: Text(strings.emptyThreadHint))
              : ListView.builder(
                  key: const ValueKey('contact-history'),
                  controller: controller,
                  reverse: true,
                  padding: const EdgeInsets.all(16),
                  itemCount: itemCount + (hasMore ? 1 : 0),
                  itemBuilder: (context, index) => index < itemCount
                      ? itemBuilder(context, index)
                      : Center(
                          child: TextButton(
                            onPressed: onOlder,
                            child: Text(strings.loadOlder),
                          ),
                        ),
                ),
        ),
        if (onLatest != null)
          PositionedDirectional(
            bottom: 12,
            end: 14,
            child: FloatingActionButton.small(
              key: const ValueKey('contact-latest'),
              heroTag: null,
              tooltip: strings.latestMessages,
              onPressed: onLatest,
              child: Badge(
                isLabelVisible: unread > 0,
                label: Text('$unread'),
                child: const Icon(Icons.keyboard_arrow_down_rounded),
              ),
            ),
          ),
      ],
    );
  }
}

class SwipeReply extends StatelessWidget {
  const SwipeReply({
    required Key key,
    required this.onReply,
    required this.child,
    this.highlighted = false,
    this.outgoing = false,
  }) : super(key: key);

  final VoidCallback onReply;
  final Widget child;
  final bool highlighted;
  final bool outgoing;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final direction = outgoing
        ? DismissDirection.endToStart
        : DismissDirection.startToEnd;
    return Dismissible(
      key: ValueKey(key),
      direction: direction,
      dismissThresholds: {direction: .18},
      confirmDismiss: (_) async {
        onReply();
        return false;
      },
      background: Align(
        alignment: outgoing
            ? AlignmentDirectional.centerEnd
            : AlignmentDirectional.centerStart,
        child: Padding(
          padding: EdgeInsetsDirectional.only(
            start: outgoing ? 0 : 12,
            end: outgoing ? 12 : 0,
          ),
          child: Icon(Icons.reply_rounded, color: colors.primary),
        ),
      ),
      child: ColoredBox(
        color: highlighted
            ? colors.primary.withValues(alpha: .13)
            : Colors.transparent,
        child: child,
      ),
    );
  }
}
