import 'package:flutter/semantics.dart' show CustomSemanticsAction;
import 'package:material_ui/material_ui.dart';

class ConversationRow extends StatelessWidget {
  const ConversationRow({
    super.key,
    required this.title,
    required this.preview,
    required this.avatar,
    required this.onTap,
    this.activity,
    this.unread = 0,
    this.muted = false,
    this.selected = false,
    this.typing = false,
    this.pinned = false,
    this.mention = false,
    this.outlined = false,
    this.onActions,
  });

  final String title;
  final String preview;
  final Widget avatar;
  final VoidCallback onTap;
  final DateTime? activity;
  final int unread;
  final bool muted;
  final bool selected;
  final bool typing;
  final bool pinned;

  /// Something unread is about this user.
  final bool mention;
  final bool outlined;
  final void Function(BuildContext, Offset?)? onActions;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final time = activity?.toLocal();
    final hasUnread = unread > 0;
    return Padding(
      padding: outlined
          ? const EdgeInsetsDirectional.fromSTEB(4, 0, 4, 6)
          : const EdgeInsets.only(bottom: 2),
      child: Semantics(
        customSemanticsActions: onActions == null
            ? const {}
            : {
                CustomSemanticsAction(
                  label: MaterialLocalizations.of(context).moreButtonTooltip,
                ): () =>
                    onActions!(context, null),
              },
        child: GestureDetector(
          onSecondaryTapUp: onActions == null
              ? null
              : (event) => onActions!(context, event.globalPosition),
          child: ListTile(
            contentPadding: const EdgeInsets.symmetric(horizontal: 10),
            minVerticalPadding: outlined ? 14 : 10,
            horizontalTitleGap: outlined ? 14 : 12,
            shape: RoundedRectangleBorder(
              side: outlined
                  ? BorderSide(color: colors.outline)
                  : BorderSide.none,
              borderRadius: BorderRadius.circular(outlined ? 18 : 16),
            ),
            selected: selected,
            selectedTileColor: colors.primaryContainer.withValues(alpha: 0.72),
            tileColor: selected
                ? null
                : outlined
                ? hasUnread
                      ? colors.surfaceContainerHigh
                      : colors.surfaceContainerLow
                : hasUnread
                ? colors.surfaceContainerHigh
                : null,
            leading: avatar,
            title: Row(
              children: [
                Flexible(
                  child: Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontWeight: hasUnread
                          ? FontWeight.w700
                          : outlined
                          ? FontWeight.w600
                          : FontWeight.w500,
                    ),
                  ),
                ),
                if (pinned) ...[
                  const SizedBox(width: 4),
                  Icon(Icons.push_pin_rounded, size: 14, color: colors.primary),
                ],
              ],
            ),
            subtitle: Text(
              preview.replaceAll('\n', ' '),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: typing
                    ? colors.primary
                    : hasUnread
                    ? colors.onSurface
                    : colors.onSurfaceVariant,
                fontWeight: typing || hasUnread
                    ? FontWeight.w500
                    : FontWeight.w400,
              ),
            ),
            trailing: time == null && unread == 0 && !muted
                ? null
                : Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      if (time != null)
                        Text(
                          _activityLabel(context, time),
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: hasUnread && !muted
                                ? colors.primary
                                : colors.onSurfaceVariant,
                          ),
                        ),
                      if (unread > 0)
                        Badge(
                          backgroundColor: muted && !mention
                              ? colors.surfaceContainerHighest
                              : colors.primary,
                          textColor: muted && !mention
                              ? colors.onSurface
                              : colors.onPrimary,
                          label: Text(mention ? '@ $unread' : '$unread'),
                        )
                      else if (muted)
                        const Icon(Icons.notifications_off_outlined, size: 18),
                    ],
                  ),
            onTap: onTap,
            onLongPress: onActions == null
                ? null
                : () => onActions!(context, null),
          ),
        ),
      ),
    );
  }

  String _activityLabel(BuildContext context, DateTime time) {
    final locale = MaterialLocalizations.of(context);
    if (!DateUtils.isSameDay(time, DateTime.now())) {
      return locale.formatShortDate(time);
    }
    return locale.formatTimeOfDay(
      TimeOfDay.fromDateTime(time),
      alwaysUse24HourFormat: MediaQuery.alwaysUse24HourFormatOf(context),
    );
  }
}
