import 'package:material_ui/material_ui.dart';

import '../l10n/app_localizations.dart';

enum ConversationAction { pin, mute }

Future<ConversationAction?> showConversationActions(
  BuildContext context, {
  required bool pinned,
  required bool muted,
  Offset? position,
}) {
  final strings = AppLocalizations.of(context);
  final overlay =
      Navigator.of(context).overlay!.context.findRenderObject()! as RenderBox;
  final row = context.findRenderObject()! as RenderBox;
  final point = overlay.globalToLocal(
    position ?? row.localToGlobal(row.size.center(Offset.zero)),
  );
  return showMenu<ConversationAction>(
    context: context,
    position: RelativeRect.fromRect(
      point & Size.zero,
      Offset.zero & overlay.size,
    ),
    items: [
      PopupMenuItem(
        value: ConversationAction.pin,
        child: ListTile(
          contentPadding: EdgeInsets.zero,
          leading: Icon(
            pinned ? Icons.push_pin_outlined : Icons.push_pin_rounded,
          ),
          title: Text(pinned ? strings.chatUnpin : strings.chatPin),
        ),
      ),
      PopupMenuItem(
        value: ConversationAction.mute,
        child: ListTile(
          contentPadding: EdgeInsets.zero,
          leading: Icon(
            muted
                ? Icons.notifications_outlined
                : Icons.notifications_off_outlined,
          ),
          title: Text(muted ? strings.contactUnmute : strings.contactMute),
        ),
      ),
    ],
  );
}
