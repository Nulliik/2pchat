import 'package:material_ui/material_ui.dart';

import '../l10n/app_localizations.dart';

enum ConversationAction { pin, mute, clearHistory, deleteChat }

Future<ConversationAction?> showConversationActions(
  BuildContext context, {
  required bool pinned,
  required bool muted,
  bool peerConversation = false,
  Offset? position,
}) {
  final strings = AppLocalizations.of(context);
  final overlay =
      Navigator.of(context).overlay!.context.findRenderObject()! as RenderBox;
  final row = context.findRenderObject()! as RenderBox;
  final global = position ?? row.localToGlobal(row.size.center(Offset.zero));
  final point = overlay.globalToLocal(global);
  final colors = Theme.of(context).colorScheme;
  final actions = <(ConversationAction, IconData, String)>[
    (
      ConversationAction.pin,
      pinned ? Icons.push_pin_outlined : Icons.push_pin_rounded,
      pinned ? strings.chatUnpin : strings.chatPin,
    ),
    (
      ConversationAction.mute,
      muted ? Icons.notifications_outlined : Icons.notifications_off_outlined,
      muted ? strings.contactUnmute : strings.contactMute,
    ),
  ];
  if (peerConversation) {
    actions.addAll([
      (
        ConversationAction.clearHistory,
        Icons.delete_sweep_outlined,
        strings.contactClear,
      ),
      (
        ConversationAction.deleteChat,
        Icons.delete_outline_rounded,
        strings.contactDeleteChat,
      ),
    ]);
  }
  return showMenu<ConversationAction>(
    context: context,
    position: RelativeRect.fromRect(
      point & Size.zero,
      Offset.zero & overlay.size,
    ),
    color: colors.surfaceContainerHigh,
    elevation: 8,
    shape: RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(20),
      side: BorderSide(color: colors.outlineVariant),
    ),
    menuPadding: const EdgeInsets.all(8),
    items: [
      for (final (action, icon, label) in actions)
        PopupMenuItem(
          value: action,
          height: 56,
          padding: const EdgeInsets.symmetric(horizontal: 12),
          child: Row(
            children: [
              Icon(
                icon,
                color:
                    action == ConversationAction.clearHistory ||
                        action == ConversationAction.deleteChat
                    ? colors.error
                    : colors.onSurfaceVariant,
              ),
              const SizedBox(width: 14),
              Expanded(child: Text(label)),
            ],
          ),
        ),
    ],
  );
}
