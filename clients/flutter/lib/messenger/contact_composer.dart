import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../chat/composer_style.dart';
import '../l10n/app_localizations.dart';
import '../media/voice_composer.dart';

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

  /// Shown in groups.
  final VoidCallback? onPoll;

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
                  key: const ValueKey('contact-sticker'),
                  tooltip: strings.stickers,
                  onPressed: onSticker,
                  icon: const Icon(Icons.emoji_emotions_outlined),
                ),
                IconButton(
                  key: const ValueKey('contact-attach'),
                  tooltip: strings.attachFile,
                  onPressed: onAttach,
                  icon: const Icon(Icons.attach_file_rounded),
                ),
                if (onPoll != null && !hasText)
                  IconButton(
                    key: const ValueKey('group-poll'),
                    tooltip: strings.groupPoll,
                    onPressed: onPoll,
                    icon: const Icon(Icons.poll_outlined),
                  ),
                Expanded(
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
                      decoration: composerDecoration(
                        context,
                        strings.messageHint,
                      ),
                    ),
                  ),
                ),
              ],
              const SizedBox(width: 8),
              if (idle && (editing || hasText))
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
          );
        },
      ),
    );
  }
}
