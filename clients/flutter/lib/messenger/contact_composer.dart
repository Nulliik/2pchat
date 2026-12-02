import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../chat/composer_style.dart';
import '../l10n/app_localizations.dart';
import '../media/voice_composer.dart';

class _AttachmentAction extends StatelessWidget {
  const _AttachmentAction({
    required this.width,
    required this.icon,
    required this.label,
    required this.onTap,
  });
  final double width;
  final IconData icon;
  final String label;
  final VoidCallback? onTap;
  @override
  Widget build(BuildContext context) => SizedBox(
    width: width,
    child: InkWell(
      onTap: onTap == null
          ? null
          : () {
              Navigator.pop(context);
              onTap!();
            },
      borderRadius: BorderRadius.circular(16),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 12),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            CircleAvatar(radius: 28, child: Icon(icon)),
            const SizedBox(height: 8),
            Text(label, maxLines: 1, overflow: TextOverflow.ellipsis),
          ],
        ),
      ),
    ),
  );
}

class ContactComposer extends StatelessWidget {
  const ContactComposer({
    super.key,
    required this.draft,
    required this.focus,
    required this.voice,
    required this.editing,
    required this.onChanged,
    required this.onSend,
    required this.onVoiceError,
    required this.onVoiceShort,
    this.onSticker,
    this.onAttach,
    this.onCamera,
    this.onGallery,
    this.onVideo,
    this.onFile,
    this.onPoll,
  });

  final TextEditingController draft;
  final FocusNode focus;
  final VoiceComposer voice;
  final bool editing;
  final ValueChanged<String> onChanged;
  final VoidCallback onSend;
  final ValueChanged<Object> onVoiceError;
  final VoidCallback onVoiceShort;
  final VoidCallback? onSticker;
  final VoidCallback? onAttach;
  final VoidCallback? onCamera;
  final VoidCallback? onGallery;
  final VoidCallback? onVideo;
  final VoidCallback? onFile;

  /// Shown in groups.
  final VoidCallback? onPoll;

  Future<void> _showAttachmentOptions(
    BuildContext context,
    AppLocalizations strings,
  ) async {
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (context) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 20),
          child: Wrap(
            alignment: WrapAlignment.spaceAround,
            runSpacing: 8,
            children: [
              if (onPoll != null)
                _AttachmentAction(
                  width: 76,
                  icon: Icons.poll_outlined,
                  label: strings.groupPoll,
                  onTap: onPoll,
                ),
              _AttachmentAction(
                width: 76,
                icon: Icons.photo_library_outlined,
                label: strings.attachmentGallery,
                onTap: onGallery ?? onAttach,
              ),
              if (onCamera != null)
                _AttachmentAction(
                  width: 76,
                  icon: Icons.photo_camera_outlined,
                  label: strings.attachmentCamera,
                  onTap: onCamera,
                ),
              _AttachmentAction(
                width: 76,
                icon: Icons.gif_box_outlined,
                label: strings.attachmentGif,
                onTap: onGallery ?? onAttach,
              ),
              _AttachmentAction(
                width: 76,
                icon: Icons.videocam_outlined,
                label: strings.video,
                onTap: onVideo ?? onAttach,
              ),
              _AttachmentAction(
                width: 76,
                icon: Icons.insert_drive_file_outlined,
                label: strings.attachmentFile,
                onTap: onFile ?? onAttach,
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final strings = AppLocalizations.of(context);
    return Padding(
      padding: const EdgeInsets.all(12),
      child: ListenableBuilder(
        listenable: Listenable.merge([voice, draft]),
        builder: (context, _) {
          final idle = voice.phase == VoicePhase.idle;
          final hasText = draft.text.trim().isNotEmpty;
          return Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              if (!idle)
                Expanded(
                  child: VoicePanel(composer: voice, onError: onVoiceError),
                )
              else ...[
                IconButton(
                  key: const ValueKey('contact-attach'),
                  tooltip: strings.attachFile,
                  onPressed: onAttach == null
                      ? null
                      : () => _showAttachmentOptions(context, strings),
                  icon: const Icon(Icons.attach_file_rounded),
                ),
                const SizedBox(width: 4),
                Expanded(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(minHeight: 60),
                    child: CallbackShortcuts(
                      bindings: {
                        const SingleActivator(
                          LogicalKeyboardKey.enter,
                          control: true,
                        ): onSend,
                      },
                      child: TextField(
                        key: const ValueKey('contact-draft'),
                        controller: draft,
                        focusNode: focus,
                        onChanged: onChanged,
                        minLines: 1,
                        maxLines: 4,
                        maxLength: 4000,
                        textCapitalization: TextCapitalization.sentences,
                        decoration:
                            composerDecoration(
                              context,
                              strings.messageHint,
                            ).copyWith(
                              contentPadding: const EdgeInsets.symmetric(
                                horizontal: 18,
                                vertical: 18,
                              ),
                            ),
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 4),
                IconButton(
                  key: const ValueKey('contact-sticker'),
                  tooltip: strings.stickers,
                  onPressed: onSticker,
                  icon: const Icon(Icons.emoji_emotions_outlined),
                ),
                if (editing || hasText)
                  IconButton.filled(
                    key: const ValueKey('contact-send'),
                    style: IconButton.styleFrom(
                      minimumSize: const Size.square(48),
                    ),
                    onPressed: hasText ? onSend : null,
                    tooltip: strings.peerSend,
                    icon: const Icon(Icons.arrow_upward_rounded),
                  )
                else
                  VoiceButton(
                    composer: voice,
                    onSend: voice.send,
                    onError: onVoiceError,
                    onShort: onVoiceShort,
                  ),
              ],
            ],
          );
        },
      ),
    );
  }
}
