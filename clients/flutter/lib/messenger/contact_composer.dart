import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../chat/composer_style.dart';
import '../l10n/app_localizations.dart';
import '../media/voice_composer.dart';

class _AttachmentAction extends StatelessWidget {
  const _AttachmentAction({
    required this.icon,
    required this.label,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Semantics(
      button: true,
      enabled: onTap != null,
      label: label,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(14),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 1, horizontal: 2),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 52,
                height: 52,
                decoration: BoxDecoration(
                  color: colors.primaryContainer.withValues(alpha: 0.36),
                  shape: BoxShape.circle,
                  border: Border.all(
                    color: colors.primary.withValues(alpha: 0.28),
                  ),
                ),
                child: Icon(icon, color: colors.primary, size: 27),
              ),
              const SizedBox(height: 4),
              Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.labelLarge
                    ?.copyWith(fontWeight: FontWeight.w600),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class ContactComposer extends StatefulWidget {
  const ContactComposer({
    super.key,
    required this.draft,
    required this.focus,
    required this.voice,
    required this.editing,
    this.busy = false,
    required this.onChanged,
    required this.onSend,
    required this.onVoiceError,
    required this.onVoiceShort,
    this.onSticker,
    this.onAttach,
    this.onGallery,
    this.onGif,
    this.onVideo,
    this.onFile,
    this.onPoll,
  });

  final TextEditingController draft;
  final FocusNode focus;
  final VoiceComposer voice;
  final bool editing;
  final bool busy;
  final ValueChanged<String> onChanged;
  final VoidCallback onSend;
  final ValueChanged<Object> onVoiceError;
  final VoidCallback onVoiceShort;
  final VoidCallback? onSticker;
  final VoidCallback? onAttach;
  final VoidCallback? onGallery;

  /// Opens the saved GIFs.
  final VoidCallback? onGif;
  final VoidCallback? onVideo;
  final VoidCallback? onFile;

  /// Shown in groups.
  final VoidCallback? onPoll;

  @override
  State<ContactComposer> createState() => _ContactComposerState();
}

class _ContactComposerState extends State<ContactComposer> {
  bool _attachmentsOpen = false;

  void _toggleAttachments() =>
      setState(() => _attachmentsOpen = !_attachmentsOpen);

  void _chooseAttachment(VoidCallback? action) {
    setState(() => _attachmentsOpen = false);
    action?.call();
  }

  Widget _attachmentPanel(BuildContext context, AppLocalizations strings) {
    final actions = [
      (
        Icons.photo_library_outlined,
        strings.attachmentGallery,
        widget.onGallery ?? widget.onAttach,
      ),
      (
        Icons.videocam_outlined,
        strings.video,
        widget.onVideo ?? widget.onAttach,
      ),
      (
        Icons.emoji_emotions_outlined,
        strings.attachmentGif,
        widget.onGif ?? widget.onGallery ?? widget.onAttach,
      ),
      (
        Icons.insert_drive_file_outlined,
        strings.attachmentFile,
        widget.onFile ?? widget.onAttach,
      ),
      if (widget.onPoll != null)
        (Icons.poll_outlined, strings.groupPoll, widget.onPoll),
    ];
    final duration = MediaQuery.disableAnimationsOf(context)
        ? Duration.zero
        : const Duration(milliseconds: 220);
    return ClipRect(
      child: AnimatedSize(
        duration: duration,
        curve: Curves.easeOutCubic,
        alignment: Alignment.topCenter,
        child: AnimatedSwitcher(
          duration: duration,
          reverseDuration: MediaQuery.disableAnimationsOf(context)
              ? Duration.zero
              : const Duration(milliseconds: 160),
          switchInCurve: Curves.easeOutCubic,
          switchOutCurve: Curves.easeInCubic,
          transitionBuilder: (child, animation) => FadeTransition(
            opacity: animation,
            child: SlideTransition(
              position: Tween<Offset>(
                begin: const Offset(0, 0.08),
                end: Offset.zero,
              ).animate(animation),
              child: child,
            ),
          ),
          child: _attachmentsOpen
              ? Padding(
                  key: const ValueKey('attachment-panel'),
                  padding: const EdgeInsets.fromLTRB(8, 4, 8, 2),
                  child: SizedBox(
                    height: 82,
                    child: Row(
                      children: [
                        for (final (icon, label, onTap) in actions)
                          Expanded(
                            child: _AttachmentAction(
                              icon: icon,
                              label: label,
                              onTap: onTap == null || widget.busy
                                  ? null
                                  : () => _chooseAttachment(onTap),
                            ),
                          ),
                      ],
                    ),
                  ),
                )
              : const SizedBox(
                  key: ValueKey('attachment-panel-closed'),
                  height: 0,
                ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final strings = AppLocalizations.of(context);
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        _attachmentPanel(context, strings),
        AnimatedSwitcher(
          duration: MediaQuery.disableAnimationsOf(context)
              ? Duration.zero
              : const Duration(milliseconds: 160),
          switchInCurve: Curves.easeOutCubic,
          switchOutCurve: Curves.easeInCubic,
          child: widget.busy
              ? Padding(
                  key: const ValueKey('attachment-busy'),
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
                  child: Row(
                    children: [
                      const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          strings.attachmentSending,
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                      ),
                    ],
                  ),
                )
              : const SizedBox.shrink(key: ValueKey('attachment-idle')),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
          child: ListenableBuilder(
            listenable: Listenable.merge([widget.voice, widget.draft]),
            builder: (context, _) {
              final idle = widget.voice.phase == VoicePhase.idle;
              final hasText = widget.draft.text.trim().isNotEmpty;
              return Row(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  if (!idle)
                    Expanded(
                      child: VoicePanel(
                        composer: widget.voice,
                        onError: widget.onVoiceError,
                      ),
                    )
                  else ...[
                    ComposerSlot(
                      child: IconButton(
                        key: const ValueKey('contact-attach'),
                        tooltip: strings.attachFile,
                        onPressed: widget.onAttach == null
                            ? null
                            : _toggleAttachments,
                        icon: Icon(
                          _attachmentsOpen
                              ? Icons.close_rounded
                              : Icons.attach_file_rounded,
                        ),
                      ),
                    ),
                    const SizedBox(width: 2),
                    Expanded(
                      child: CallbackShortcuts(
                        bindings: {
                          const SingleActivator(
                            LogicalKeyboardKey.enter,
                            control: true,
                          ): widget.onSend,
                        },
                        child: TextField(
                          key: const ValueKey('contact-draft'),
                          controller: widget.draft,
                          focusNode: widget.focus,
                          onChanged: widget.onChanged,
                          minLines: 1,
                          maxLines: 4,
                          maxLength: 4000,
                          textAlignVertical: TextAlignVertical.center,
                          textCapitalization: TextCapitalization.sentences,
                          decoration: composerDecoration(
                            context,
                            strings.messageHint,
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 4),
                    ComposerSlot(
                      child: IconButton(
                        key: const ValueKey('contact-sticker'),
                        tooltip: strings.stickers,
                        onPressed: widget.onSticker,
                        icon: const Icon(Icons.emoji_emotions_outlined),
                      ),
                    ),
                    ComposerSlot(
                      child: widget.editing || hasText
                          ? IconButton.filled(
                              key: const ValueKey('contact-send'),
                              style: IconButton.styleFrom(
                                minimumSize: const Size.square(44),
                                maximumSize: const Size.square(44),
                              ),
                              onPressed: hasText ? widget.onSend : null,
                              tooltip: strings.peerSend,
                              icon: const Icon(Icons.arrow_upward_rounded),
                            )
                          : VoiceButton(
                              composer: widget.voice,
                              onSend: widget.voice.send,
                              onError: widget.onVoiceError,
                              onShort: widget.onVoiceShort,
                            ),
                    ),
                  ],
                ],
              );
            },
          ),
        ),
      ],
    );
  }
}
