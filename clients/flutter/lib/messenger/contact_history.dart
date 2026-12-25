import 'package:material_ui/material_ui.dart';

import '../chat/haptics.dart';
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
              ? Center(
                  child: Material(
                    key: const ValueKey('contact-empty-hint-surface'),
                    color: Theme.of(context).colorScheme.surface,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(18),
                      side: BorderSide(
                        color: Theme.of(context).colorScheme.outlineVariant,
                      ),
                    ),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 20,
                        vertical: 14,
                      ),
                      child: Text(
                        strings.emptyThreadHint,
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          color: Theme.of(context).colorScheme.onSurface,
                        ),
                      ),
                    ),
                  ),
                )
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
            child: FloatingActionButton(
              key: const ValueKey('contact-latest'),
              heroTag: null,
              tooltip: strings.latestMessages,
              onPressed: onLatest,
              backgroundColor: Theme.of(context).colorScheme.surface
                  .withValues(alpha: .82),
              foregroundColor: Theme.of(context).colorScheme.onSurface,
              elevation: 1,
              shape: const CircleBorder(),
              child: Badge(
                isLabelVisible: unread > 0,
                label: Text('$unread'),
                child: const Icon(Icons.keyboard_arrow_down_rounded, size: 28),
              ),
            ),
          ),
      ],
    );
  }
}

/// A message that is answered by pulling it sideways: towards the middle of
/// the chat, a short way, with a click when it is far enough to answer.
class SwipeReply extends StatefulWidget {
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

  /// How far the message goes, and how far it must go to answer.
  static const reach = 72.0;
  static const trigger = 52.0;

  @override
  State<SwipeReply> createState() => _SwipeReplyState();
}

class _SwipeReplyState extends State<SwipeReply>
    with SingleTickerProviderStateMixin {
  // The pull in pixels, always positive, towards the middle.
  late final _pull = AnimationController.unbounded(vsync: this);
  double _dragged = 0;
  bool _armed = false;

  @override
  void dispose() {
    _pull.dispose();
    super.dispose();
  }

  // Outgoing messages move left, incoming ones right, as text reads.
  double get _sign {
    final rtl = Directionality.of(context) == TextDirection.rtl;
    return (widget.outgoing ? -1.0 : 1.0) * (rtl ? -1 : 1);
  }

  void _start(DragStartDetails _) {
    _pull.stop();
    _dragged = _pull.value;
    _armed = _pull.value >= SwipeReply.trigger;
  }

  void _update(DragUpdateDetails details) {
    _dragged = (_dragged + details.delta.dx * _sign).clamp(0.0, 400.0);
    // Harder the further it goes, never past the reach.
    final pulled =
        SwipeReply.reach * (1 - 1 / (1 + _dragged / SwipeReply.reach * 3));
    _pull.value = pulled.clamp(0.0, SwipeReply.reach);
    final armed = _pull.value >= SwipeReply.trigger;
    if (armed && !_armed) Haptics.done();
    _armed = armed;
  }

  void _end(DragEndDetails _) {
    if (_armed) widget.onReply();
    _armed = false;
    _dragged = 0;
    _pull.animateTo(
      0,
      duration: const Duration(milliseconds: 220),
      curve: Curves.easeOutBack,
    );
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return GestureDetector(
      behavior: HitTestBehavior.translucent,
      onHorizontalDragStart: _start,
      onHorizontalDragUpdate: _update,
      onHorizontalDragEnd: _end,
      onHorizontalDragCancel: () => _end(DragEndDetails()),
      child: ColoredBox(
        color: widget.highlighted
            ? colors.primary.withValues(alpha: .13)
            : Colors.transparent,
        child: AnimatedBuilder(
          animation: _pull,
          builder: (context, child) {
            final pulled = _pull.value.clamp(0.0, SwipeReply.reach);
            final shown = (pulled / SwipeReply.trigger).clamp(0.0, 1.0);
            return Stack(
              alignment: widget.outgoing
                  ? AlignmentDirectional.centerEnd
                  : AlignmentDirectional.centerStart,
              children: [
                if (shown > 0)
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    child: Opacity(
                      opacity: shown,
                      child: Transform.scale(
                        scale: 0.6 + 0.4 * shown,
                        child: CircleAvatar(
                          radius: 16,
                          backgroundColor: shown >= 1
                              ? colors.primary
                              : colors.surfaceContainerHighest,
                          child: Icon(
                            Icons.reply_rounded,
                            size: 18,
                            color: shown >= 1
                                ? colors.onPrimary
                                : colors.onSurfaceVariant,
                          ),
                        ),
                      ),
                    ),
                  ),
                Transform.translate(
                  offset: Offset(pulled * _sign, 0),
                  child: child,
                ),
              ],
            );
          },
          child: widget.child,
        ),
      ),
    );
  }
}
