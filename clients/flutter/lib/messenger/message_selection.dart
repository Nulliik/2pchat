import 'package:material_ui/material_ui.dart';

import '../l10n/app_localizations.dart';

/// Lets the back button end a selection before it leaves the chat.
class BackGuard {
  VoidCallback? cancel;

  /// Whether there was something to end.
  bool take() {
    final end = cancel;
    cancel = null;
    end?.call();
    return end != null;
  }
}

/// A message that a tap selects while others are, instead of what it does
/// otherwise.
class SelectableMessage extends StatelessWidget {
  const SelectableMessage({
    super.key,
    required this.selected,
    required this.onToggle,
    required this.child,
  });

  final bool selected;
  final VoidCallback onToggle;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Semantics(
      selected: selected,
      button: true,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onToggle,
        child: ColoredBox(
          color: selected
              ? colors.primary.withValues(alpha: .13)
              : Colors.transparent,
          child: Row(
            children: [
              Padding(
                padding: const EdgeInsetsDirectional.only(end: 8),
                child: Icon(
                  selected
                      ? Icons.check_circle_rounded
                      : Icons.radio_button_unchecked_rounded,
                  color: selected ? colors.primary : colors.onSurfaceVariant,
                ),
              ),
              Expanded(child: AbsorbPointer(child: child)),
            ],
          ),
        ),
      ),
    );
  }
}

/// Stands in place of the title while messages are selected. An action that
/// does not fit all of them is null and not shown.
class SelectionBar extends StatelessWidget implements PreferredSizeWidget {
  const SelectionBar({
    super.key,
    required this.count,
    required this.onClose,
    this.onCopy,
    this.onForward,
    this.onDelete,
  });

  final int count;
  final VoidCallback onClose;
  final VoidCallback? onCopy;
  final VoidCallback? onForward;
  final VoidCallback? onDelete;

  @override
  Size get preferredSize => const Size.fromHeight(kToolbarHeight);

  @override
  Widget build(BuildContext context) {
    final strings = AppLocalizations.of(context);
    Widget action(String name, IconData icon, String label, VoidCallback run) =>
        IconButton(
          key: ValueKey('selection-$name'),
          tooltip: label,
          onPressed: run,
          icon: Icon(icon),
        );
    return AppBar(
      leading: IconButton(
        key: const ValueKey('selection-close'),
        tooltip: strings.cancel,
        onPressed: onClose,
        icon: const Icon(Icons.close_rounded),
      ),
      title: Text(strings.selectedCount(count)),
      actions: [
        if (onCopy case final run?)
          action('copy', Icons.copy_rounded, strings.messageCopy, run),
        if (onForward case final run?)
          action('forward', Icons.forward_rounded, strings.messageForward, run),
        if (onDelete case final run?)
          action(
            'delete',
            Icons.delete_outline_rounded,
            strings.selectionDelete,
            run,
          ),
      ],
    );
  }
}

/// Asks before several messages are deleted: true for everyone, false only
/// here, null not at all.
Future<bool?> askDeleteSelected(
  BuildContext context,
  int count, {
  required bool here,
  required bool everywhere,
}) => showDialog<bool>(
  context: context,
  builder: (context) {
    final strings = AppLocalizations.of(context);
    return AlertDialog(
      title: Text(strings.selectionDeleteTitle(count)),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(strings.cancel),
        ),
        if (here)
          TextButton(
            key: const ValueKey('selection-delete-here'),
            onPressed: () => Navigator.pop(context, false),
            child: Text(strings.messageDelete),
          ),
        if (everywhere)
          TextButton(
            key: const ValueKey('selection-delete-all'),
            onPressed: () => Navigator.pop(context, true),
            child: Text(strings.messageDeleteForAll),
          ),
      ],
    );
  },
);
