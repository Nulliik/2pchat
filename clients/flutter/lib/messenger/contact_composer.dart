import 'package:flutter/services.dart';
import 'package:flutter/semantics.dart' show CustomSemanticsAction;
import 'package:material_ui/material_ui.dart';

import '../chat/attachment_panel.dart';
import '../chat/composer_style.dart';
import '../chat/haptics.dart';
import '../l10n/app_localizations.dart';
import '../keyboard_privacy.dart';
import '../media/voice_composer.dart';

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
    this.onSendOneTime,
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
  final VoidCallback? onSendOneTime;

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
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      AttachmentPanel(
                        actions: [
                          for (final (icon, label, onTap) in actions)
                            (
                              icon: icon,
                              label: label,
                              onTap: onTap == null || widget.busy
                                  ? null
                                  : () => _chooseAttachment(onTap),
                            ),
                        ],
                      ),
                    ],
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
                          enableIMEPersonalizedLearning:
                              !KeyboardPrivacyScope.of(context).enabled,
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
                          ? _SendButton(
                              enabled: hasText,
                              onSend: widget.onSend,
                              onSendOneTime: widget.onSendOneTime,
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

class _SendButton extends StatefulWidget {
  const _SendButton({
    required this.enabled,
    required this.onSend,
    required this.onSendOneTime,
  });

  final bool enabled;
  final VoidCallback onSend;
  final VoidCallback? onSendOneTime;

  @override
  State<_SendButton> createState() => _SendButtonState();
}

class _SendButtonState extends State<_SendButton> {
  bool _holding = false;

  @override
  Widget build(BuildContext context) {
    final duration = MediaQuery.disableAnimationsOf(context)
        ? Duration.zero
        : const Duration(milliseconds: 180);
    final strings = AppLocalizations.of(context);
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Tooltip(
          message: strings.peerSend,
          child: Semantics(
            button: true,
            onTap: widget.enabled ? widget.onSend : null,
            customSemanticsActions: {
              if (widget.enabled && widget.onSendOneTime != null)
                CustomSemanticsAction(label: strings.sendOnce):
                    widget.onSendOneTime!,
            },
            child: GestureDetector(
              key: const ValueKey('contact-send'),
              onTap: widget.enabled ? widget.onSend : null,
              onLongPressStart: widget.enabled && widget.onSendOneTime != null
                  ? (_) {
                      setState(() => _holding = true);
                      Haptics.press();
                    }
                  : null,
              onLongPressCancel: _resetHold,
              onLongPressEnd: widget.onSendOneTime == null
                  ? null
                  : (_) {
                      _resetHold();
                      if (widget.enabled) widget.onSendOneTime!();
                    },
              child: Stack(
                clipBehavior: Clip.none,
                children: [
                  if (_holding)
                    Positioned(
                      right: 0,
                      bottom: 52,
                      child: TweenAnimationBuilder<double>(
                        tween: Tween(begin: 0.85, end: 1),
                        duration: duration,
                        builder: (context, scale, child) =>
                            Transform.scale(scale: scale, child: child),
                        child: Material(
                          color: Theme.of(context).colorScheme.inverseSurface,
                          borderRadius: BorderRadius.circular(16),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 12,
                              vertical: 8,
                            ),
                            child: Text(
                              strings.attachmentViewOnce,
                              style: TextStyle(
                                color: Theme.of(context)
                                    .colorScheme
                                    .onInverseSurface,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  AnimatedScale(
                    scale: _holding ? 1.12 : 1,
                    duration: duration,
                    curve: Curves.easeOutCubic,
                    child: Material(
                      color: Theme.of(context).colorScheme.primary,
                      shape: const CircleBorder(),
                      clipBehavior: Clip.antiAlias,
                      child: SizedBox.square(
                        dimension: 44,
                        child: Center(
                          child: AnimatedSwitcher(
                            duration: duration,
                            child: Icon(
                              _holding
                                  ? Icons.timer_10_rounded
                                  : Icons.arrow_upward_rounded,
                              key: ValueKey(_holding),
                              color: Theme.of(context).colorScheme.onPrimary,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
        if (widget.onSendOneTime != null)
          MenuAnchor(
            menuChildren: [
              MenuItemButton(
                key: const ValueKey('contact-send-once'),
                onPressed: widget.enabled ? widget.onSendOneTime : null,
                leadingIcon: const Icon(Icons.timer_10_outlined),
                child: Text(strings.sendOnce),
              ),
            ],
            builder: (context, controller, child) => IconButton(
              key: const ValueKey('contact-send-options'),
              tooltip: strings.sendOptions,
              onPressed: widget.enabled ? controller.open : null,
              icon: const Icon(Icons.more_horiz_rounded),
            ),
          ),
      ],
    );
  }

  void _resetHold() {
    if (_holding && mounted) setState(() => _holding = false);
  }
}
