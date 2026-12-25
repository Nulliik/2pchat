import 'package:material_ui/material_ui.dart';

import '../engine/engine_service.dart';
import '../groups/group_models.dart';
import '../groups/group_page.dart';
import '../l10n/app_localizations.dart';
import '../media/media_files.dart';
import '../peer/peer_message_store.dart';
import '../stickers/sticker_packs.dart';
import 'messenger_hub.dart';
import 'profile_dialog.dart';

/// The reactions offered first, and the rest behind a button.
const messageReactions = ['👍', '❤️', '😂', '😮', '😢', '🙏', '🔥', '👎'];
const moreReactions = [
  '🥰', '😍', '😁', '🤣', '😊', '😎', '🤔', '😐', //
  '😴', '🤯', '😱', '😡', '🥺', '😭', '🤗', '🤝', //
  '👏', '🙌', '💪', '👌', '✌️', '🤞', '👀', '🎉', //
  '💯', '✅', '❌', '⚡', '💔', '💩', '🤡', '👻', //
  '🌚', '🍌', '🍓', '☕', '🍾', '🏆', '❤️‍🔥', '🫡', //
];

/// Reactions to choose from; those in [selected] are this user's already, and
/// choosing one of them takes it back.
class ReactionPicker extends StatefulWidget {
  const ReactionPicker({
    super.key,
    required this.selected,
    required this.onPick,
  });

  final Set<String> selected;
  final ValueChanged<String> onPick;

  @override
  State<ReactionPicker> createState() => _ReactionPickerState();
}

class _ReactionPickerState extends State<ReactionPicker> {
  bool _more = false;

  Widget _emoji(String emoji) {
    final colors = Theme.of(context).colorScheme;
    final chosen = widget.selected.contains(emoji);
    return IconButton(
      key: ValueKey('reaction-$emoji'),
      tooltip: emoji,
      isSelected: chosen,
      style: IconButton.styleFrom(
        backgroundColor: chosen ? colors.primaryContainer : null,
      ),
      onPressed: () => widget.onPick(emoji),
      icon: Text(emoji, style: const TextStyle(fontSize: 24)),
    );
  }

  @override
  Widget build(BuildContext context) {
    final strings = MaterialLocalizations.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Wrap(
          spacing: 4,
          runSpacing: 4,
          children: [
            for (final emoji in messageReactions) _emoji(emoji),
            // Chosen from the others earlier: shown here too, to take back.
            for (final emoji in widget.selected)
              if (!messageReactions.contains(emoji) && !_more) _emoji(emoji),
            IconButton(
              key: const ValueKey('reaction-more'),
              tooltip: _more ? strings.collapsedHint : strings.expandedHint,
              onPressed: () => setState(() => _more = !_more),
              icon: Icon(
                _more ? Icons.expand_less_rounded : Icons.add_reaction_outlined,
              ),
            ),
          ],
        ),
        if (_more) ...[
          const SizedBox(height: 4),
          Wrap(
            spacing: 4,
            runSpacing: 4,
            children: [for (final emoji in moreReactions) _emoji(emoji)],
          ),
        ],
      ],
    );
  }
}

/// What a message is called where it is not shown itself.
String messagePreview(AppLocalizations strings, PeerMessage message) {
  if (message.file?.oneTime == true) {
    return message.file!.state == FileState.viewed
        ? strings.messageDeleted
        : strings.attachmentViewOnce;
  }
  if (message.oneTime) {
    if (message.text.isNotEmpty) return strings.attachmentViewOnce;
    return message.outgoing && message.read
        ? strings.messageDeleted
        : strings.messageExpired;
  }
  if (message.notice) {
    return switch ((message.text, message.outgoing)) {
      (noticeWallpaperSet, true) => strings.noticeWallpaperSetByMe,
      (noticeWallpaperSet, false) => strings.noticeWallpaperSet,
      (noticeWallpaperRemoved, true) => strings.noticeWallpaperRemovedByMe,
      (noticeWallpaperRemoved, false) => strings.noticeWallpaperRemoved,
      (noticeVerifyRequest, true) => strings.noticeVerifyRequestByMe,
      (noticeVerifyRequest, false) => strings.noticeVerifyRequest,
      (noticeVerifyYes, true) => strings.noticeVerifyYesByMe,
      (noticeVerifyYes, false) => strings.noticeVerifyYes,
      (noticeVerifyNo, true) => strings.noticeVerifyNoByMe,
      (noticeVerifyNo, false) => strings.noticeVerifyNo,
      _ => '',
    };
  }
  final file = message.file;
  if (file == null) return message.text;
  if (isSticker(file.name, file.size)) {
    return file.label.isEmpty
        ? strings.sticker
        : '${file.label} ${strings.sticker}';
  }
  if (isStickerPack(file.name)) return strings.stickerPack;
  if (isVoice(file.name, file.size)) return '🎤 ${strings.voice}';
  if (file.album != null && file.label.isEmpty) return strings.album;
  return message.text;
}

enum MessageAction {
  reply,
  copy,
  save,
  saveGif,
  forward,
  pin,
  edit,
  select,
  delete,
  deleteForAll,
}

/// The chosen action, or the chosen emoji.
typedef MessageChoice = ({MessageAction? action, String? emoji});

Future<MessageChoice?> showMessageActions(
  BuildContext context,
  PeerMessage message, {
  required bool mayForward,
}) => showModalBottomSheet<MessageChoice>(
  context: context,
  isScrollControlled: true,
  builder: (context) {
    final strings = AppLocalizations.of(context);
    Widget item(MessageAction action, IconData icon, String label) => ListTile(
      key: ValueKey('message-${action.name}'),
      leading: Icon(icon),
      title: Text(label),
      onTap: () => Navigator.pop(context, (action: action, emoji: null)),
    );
    return SafeArea(
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (!message.oneTime && message.file?.oneTime != true) ...[
              Padding(
                padding: const EdgeInsets.all(12),
                child: ReactionPicker(
                  selected: {
                    for (final reaction in message.reactions)
                      if (reaction.mine) reaction.emoji,
                  },
                  onPick: (emoji) =>
                      Navigator.pop(context, (action: null, emoji: emoji)),
                ),
              ),
              item(
                MessageAction.reply,
                Icons.reply_rounded,
                strings.messageReply,
              ),
            ],
            if (mayForward &&
                message.file?.oneTime != true &&
                (message.file == null ||
                    message.file?.state == FileState.ready))
              item(
                MessageAction.forward,
                Icons.forward_rounded,
                strings.messageForward,
              ),
            if (message.file?.state == FileState.ready &&
                message.file?.oneTime != true)
              item(
                MessageAction.save,
                Icons.download_rounded,
                strings.attachmentSave,
              ),
            if (message.file case final file?
                when file.state == FileState.ready &&
                    !file.oneTime &&
                    file.name.toLowerCase().endsWith('.gif'))
              item(
                MessageAction.saveGif,
                Icons.gif_box_outlined,
                strings.gifSave,
              ),
            if (!message.oneTime && message.file?.oneTime != true)
              item(
                MessageAction.pin,
                Icons.push_pin_outlined,
                strings.messagePin,
              ),
            if (!message.oneTime &&
                message.file?.oneTime != true &&
                (message.file == null || message.file!.label.isNotEmpty))
              item(MessageAction.copy, Icons.copy_rounded, strings.messageCopy),
            if (message.outgoing && message.delivered && message.file == null)
              item(MessageAction.edit, Icons.edit_rounded, strings.messageEdit),
            item(
              MessageAction.select,
              Icons.check_circle_outline_rounded,
              strings.messageSelect,
            ),
            item(
              MessageAction.delete,
              Icons.delete_outline_rounded,
              strings.messageDelete,
            ),
            if (message.outgoing)
              item(
                MessageAction.deleteForAll,
                Icons.delete_forever_outlined,
                strings.messageDeleteForAll,
              ),
          ],
        ),
      ),
    );
  },
);

/// Asks to which contact or group a message goes, a group as
/// [GroupFileRef.peerOf] names it.
Future<String?> chooseRecipient(
  BuildContext context,
  MessengerHub hub, {
  required bool file,
}) {
  final contacts = [
    for (final thread in hub.threads)
      if (thread.saved) thread,
  ];
  final groups = [
    for (final row in hub.groups.rows)
      if (row.state == GroupState.active && (file ? row.canMedia : row.canPost))
        row,
  ];
  return showDialog<String>(
    context: context,
    builder: (context) => SimpleDialog(
      title: Text(AppLocalizations.of(context).messageForward),
      children: [
        for (final contact in contacts)
          SimpleDialogOption(
            key: ValueKey('forward-${contact.peer}'),
            onPressed: () => Navigator.pop(context, contact.peer),
            child: Row(
              children: [
                ProfileAvatar(
                  name: contact.title,
                  avatar: contact.profile.avatar,
                ),
                const SizedBox(width: 12),
                Expanded(child: Text(contact.title)),
              ],
            ),
          ),
        for (final group in groups)
          SimpleDialogOption(
            key: ValueKey('forward-${group.id}'),
            onPressed: () =>
                Navigator.pop(context, GroupFileRef.peerOf(group.id)),
            child: Row(
              children: [
                GroupAvatar(groups: hub.groups, row: group),
                const SizedBox(width: 12),
                Expanded(child: Text(group.title)),
              ],
            ),
          ),
      ],
    ),
  );
}
