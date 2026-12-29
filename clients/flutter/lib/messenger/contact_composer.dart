import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/semantics.dart' show CustomSemanticsAction;
import 'package:material_ui/material_ui.dart';

import '../chat/attachment_panel.dart';
import '../chat/composer_style.dart';
import '../chat/haptics.dart';
import '../l10n/app_localizations.dart';
import '../keyboard_privacy.dart';
import '../media/dictation_bar.dart';
import '../media/voice.dart';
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

  Map<String, String> _languages = const {};
  String _language = 'en';

  /// The model that a dictation waits for.
  Map<Object?, Object?>? _pack;
  bool _downloading = false;
  final _fieldScroll = ScrollController();

  @override
  void dispose() {
    _fieldScroll.dispose();
    super.dispose();
  }

  /// A field without focus does not follow its text by itself.
  void _showNewestWords() => WidgetsBinding.instance.addPostFrameCallback((_) {
    if (mounted && _fieldScroll.hasClients) {
      _fieldScroll.jumpTo(_fieldScroll.position.maxScrollExtent);
    }
  });

  void _notice(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(text)));
  }

  Future<void> _dictate() async {
    setState(() => _attachmentsOpen = false);
    // Lifting the finger must not send it any more.
    final voice = widget.voice..lock();
    final locale = Localizations.localeOf(context);
    try {
      if (_languages.isEmpty) {
        // The recording goes on, and nothing said meanwhile is lost.
        final languages = await speechLanguages();
        if (!mounted) return;
        _languages = languages;
      }
      final chosen = voice.hub.dictationLanguage;
      _language = _languages.containsKey(chosen)
          ? chosen!
          : defaultSpeechLanguage(_languages.keys, locale);
      await voice.dictate(
        widget.draft,
        language: _language,
        onText: (text) {
          if (mounted) widget.onChanged(text);
        },
        onError: _dictationError,
      );
    } catch (error) {
      _dictationError(error);
    }
  }

  Future<void> _chooseLanguage() async {
    final code = await chooseSpeechLanguage(context, _languages, _language);
    if (!mounted || code == null || code == _language) return;
    final voice = widget.voice;
    setState(() => _language = code);
    unawaited(voice.hub.setDictationLanguage(code).catchError((Object _) {}));
    if (voice.phase == VoicePhase.waiting) {
      return _recognizeKept(
        nothing: AppLocalizations.of(context).voiceNoSpeech,
      );
    }
    try {
      await voice.listenIn(code);
    } catch (error) {
      _dictationError(error);
    }
  }

  void _dictationError(Object error) {
    if (!mounted) return;
    switch (error) {
      case SpeechPackMissing(:final pack):
        unawaited(_offerPack(pack));
      case MicrophoneDenied():
        widget.onVoiceError(error);
      default:
        _notice(AppLocalizations.of(context).dictationError);
    }
  }

  /// What was said is kept meanwhile and becomes text afterwards.
  Future<void> _offerPack(Map<Object?, Object?> pack) async {
    final strings = AppLocalizations.of(context);
    _pack = pack;
    if (_downloading ||
        !await confirmSpeechPack(context, pack) ||
        !mounted ||
        _downloading) {
      return;
    }
    setState(() => _downloading = true);
    try {
      await widget.voice.hub.voice.downloadPack(
        pack['name'] as String,
        pack['path'] as String,
      );
    } catch (_) {
      _notice(strings.dictationPackError);
      return;
    } finally {
      if (mounted) {
        setState(() => _downloading = false);
      } else {
        _downloading = false;
      }
    }
    if (!mounted) return;
    // It may have been dropped, or another language chosen.
    final wanted =
        widget.voice.phase == VoicePhase.waiting && pack['code'] == _language;
    if (!wanted) return _notice(strings.dictationPackReady);
    await _recognizeKept(nothing: strings.dictationPackReady);
  }

  Future<void> _recognizeKept({required String nothing}) async {
    try {
      if (!await widget.voice.recognizeKept(_language)) _notice(nothing);
    } catch (error) {
      _dictationError(error);
    }
  }

  Future<bool> _finishDictation() async {
    try {
      if (!await widget.voice.finishDictation() && mounted) {
        _notice(AppLocalizations.of(context).voiceNoSpeech);
      }
      return true;
    } catch (error) {
      _dictationError(error);
      return false;
    }
  }

  void _offerAgain() {
    if (_pack case final pack?) unawaited(_offerPack(pack));
  }

  /// Sends the recording, or what was dictated.
  Future<bool> _sendVoice() async {
    if (widget.voice.phase == VoicePhase.waiting) {
      _offerAgain();
      return true;
    }
    if (widget.voice.phase != VoicePhase.dictating) return widget.voice.send();
    if (await _finishDictation() &&
        mounted &&
        widget.draft.text.trim().isNotEmpty) {
      widget.onSend();
    }
    return true;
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
              final waiting = widget.voice.phase == VoicePhase.waiting;
              final dictating =
                  waiting ||
                  widget.voice.phase == VoicePhase.dictating ||
                  widget.voice.phase == VoicePhase.settling;
              if (dictating) _showNewestWords();
              final onDictate = widget.voice.canDictate ? _dictate : null;
              final hasText = widget.draft.text.trim().isNotEmpty;
              final row = Row(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  if (!idle && !dictating)
                    Expanded(
                      child: VoicePanel(
                        composer: widget.voice,
                        onError: widget.onVoiceError,
                        onDictate: onDictate,
                      ),
                    )
                  else ...[
                    if (!dictating)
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
                      key: const ValueKey('contact-field'),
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
                          scrollController: _fieldScroll,
                          onChanged: widget.onChanged,
                          // Touching the text ends dictation to edit it.
                          readOnly: dictating,
                          onTap: dictating ? _finishDictation : null,
                          minLines: 1,
                          maxLines: 4,
                          maxLength: VoiceComposer.maxText,
                          textAlignVertical: TextAlignVertical.center,
                          textCapitalization: TextCapitalization.sentences,
                          decoration: composerDecoration(
                            context,
                            waiting
                                ? (_downloading
                                      ? strings.voiceDownloading
                                      : strings.voicePack)
                                : dictating
                                ? strings.dictationHint
                                : strings.messageHint,
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 4),
                    if (!dictating)
                      ComposerSlot(
                        child: IconButton(
                          key: const ValueKey('contact-sticker'),
                          tooltip: strings.stickers,
                          onPressed: widget.onSticker,
                          icon: const Icon(Icons.emoji_emotions_outlined),
                        ),
                      ),
                  ],
                  // Outside the branch above: the button must stay while a
                  // voice message is recorded, since the finger holding it
                  // sends on letting go, and a tap sends without holding.
                  ComposerSlot(
                    child: idle && (widget.editing || hasText)
                        ? _SendButton(
                            enabled: hasText,
                            onSend: widget.onSend,
                            onSendOneTime: widget.onSendOneTime,
                          )
                        : VoiceButton(
                            composer: widget.voice,
                            onSend: _sendVoice,
                            onError: widget.onVoiceError,
                            onShort: widget.onVoiceShort,
                            onDictate: onDictate,
                          ),
                  ),
                ],
              );
              return Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (dictating)
                    DictationBar(
                      composer: widget.voice,
                      language: _languages[_language] ?? _language,
                      onLanguage: _chooseLanguage,
                      onDone: _finishDictation,
                      onDownload: _offerAgain,
                      downloading: _downloading,
                    ),
                  KeyedSubtree(key: const ValueKey('contact-row'), child: row),
                ],
              );
            },
          ),
        ),
      ],
    );
  }
}

/// Sends on a tap. Holding it, or a right click, opens the other ways to send:
/// one is chosen with a tap, or by sliding to it without lifting the finger.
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
  final _menu = MenuController();
  final _focus = FocusNode();
  final _onceKey = GlobalKey();
  final _onceFocus = FocusNode();
  bool _open = false;
  bool _focused = false;
  bool _overOnce = false;

  @override
  void dispose() {
    _focus.dispose();
    _onceFocus.dispose();
    super.dispose();
  }

  void _openFromKeyboard() {
    _menu.open();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _menu.isOpen) _onceFocus.requestFocus();
    });
  }

  void _hold() {
    Haptics.press();
    _menu.open();
  }

  bool _isOverOnce(Offset position) {
    final box = _onceKey.currentContext?.findRenderObject();
    return box is RenderBox &&
        box.hasSize &&
        (Offset.zero & box.size).contains(box.globalToLocal(position));
  }

  void _slide(Offset position) {
    final over = _menu.isOpen && _isOverOnce(position);
    if (over == _overOnce) return;
    if (over) Haptics.select();
    setState(() => _overOnce = over);
  }

  void _release() {
    if (!_overOnce) return;
    setState(() => _overOnce = false);
    _sendOnce();
  }

  void _sendOnce() {
    _menu.close();
    if (widget.enabled) widget.onSendOneTime?.call();
  }

  void _cancelSlide() {
    if (_overOnce) setState(() => _overOnce = false);
  }

  /// The menu, above the button and in line with its end.
  Widget _options(
    BuildContext context,
    RawMenuOverlayInfo info,
    Duration duration,
  ) {
    final strings = AppLocalizations.of(context);
    final colors = Theme.of(context).colorScheme;
    final rtl = Directionality.of(context) == TextDirection.rtl;
    final width = info.overlaySize.width;
    return Positioned(
      left: rtl ? info.anchorRect.left : null,
      right: rtl ? null : width - info.anchorRect.right,
      bottom: info.overlaySize.height - info.anchorRect.top + 8,
      child: TapRegion(
        groupId: info.tapRegionGroupId,
        onTapOutside: (_) => _menu.close(),
        // The draft keeps the focus, and a phone its keyboard.
        child: TextFieldTapRegion(
          child: TweenAnimationBuilder<double>(
            tween: Tween(begin: 0, end: 1),
            duration: duration,
            curve: Curves.easeOutCubic,
            builder: (context, shown, child) => Opacity(
              opacity: shown,
              child: Transform.scale(
                scale: 0.9 + 0.1 * shown,
                alignment: rtl ? Alignment.bottomLeft : Alignment.bottomRight,
                child: child,
              ),
            ),
            child: Material(
              key: _onceKey,
              color: colors.surfaceContainerHigh,
              elevation: 3,
              borderRadius: BorderRadius.circular(16),
              clipBehavior: Clip.antiAlias,
              child: MenuItemButton(
                key: const ValueKey('contact-send-once'),
                focusNode: _onceFocus,
                requestFocusOnHover: false,
                closeOnActivate: false,
                onPressed: widget.enabled ? _sendOnce : null,
                style: MenuItemButton.styleFrom(
                  minimumSize: const Size(0, 52),
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  backgroundColor: _overOnce ? colors.secondaryContainer : null,
                ),
                leadingIcon: const Icon(Icons.timer_10_outlined),
                child: ConstrainedBox(
                  // A long label wraps on a narrow phone.
                  constraints: BoxConstraints(maxWidth: width - 120),
                  child: Text(strings.sendOnce),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final duration = MediaQuery.disableAnimationsOf(context)
        ? Duration.zero
        : const Duration(milliseconds: 180);
    final strings = AppLocalizations.of(context);
    final colors = Theme.of(context).colorScheme;
    final onSend = widget.enabled ? widget.onSend : null;
    final onSendOneTime = widget.enabled ? widget.onSendOneTime : null;
    final hasMenu = onSendOneTime != null;
    return RawMenuAnchor(
      controller: _menu,
      onOpen: () => setState(() => _open = true),
      onClose: () {
        if (mounted) setState(() => _open = false);
      },
      overlayBuilder: (context, info) => _options(context, info, duration),
      child: TextFieldTapRegion(
        child: Tooltip(
          message: strings.peerSend,
          // Holding opens the menu instead; a mouse still shows it.
          triggerMode: TooltipTriggerMode.manual,
          child: Semantics(
            button: true,
            onLongPressHint: hasMenu ? strings.sendOptions : null,
            customSemanticsActions: {
              CustomSemanticsAction(label: strings.sendOnce): ?onSendOneTime,
            },
            child: FocusableActionDetector(
              enabled: widget.enabled,
              focusNode: _focus,
              onShowFocusHighlight: (focused) =>
                  setState(() => _focused = focused),
              shortcuts: {
                if (hasMenu) ...const {
                  SingleActivator(LogicalKeyboardKey.contextMenu):
                      _MenuIntent(),
                  SingleActivator(LogicalKeyboardKey.f10, shift: true):
                      _MenuIntent(),
                },
              },
              actions: {
                ActivateIntent: CallbackAction<ActivateIntent>(
                  onInvoke: (_) => onSend?.call(),
                ),
                _MenuIntent: CallbackAction<_MenuIntent>(
                  onInvoke: (_) => _openFromKeyboard(),
                ),
              },
              child: GestureDetector(
                key: const ValueKey('contact-send'),
                behavior: HitTestBehavior.opaque,
                onTap: onSend,
                onSecondaryTap: hasMenu ? _menu.open : null,
                onLongPressStart: hasMenu ? (_) => _hold() : null,
                onLongPressMoveUpdate: hasMenu
                    ? (details) => _slide(details.globalPosition)
                    : null,
                onLongPressEnd: hasMenu ? (_) => _release() : null,
                onLongPressCancel: hasMenu ? _cancelSlide : null,
                child: SizedBox.square(
                  dimension: 48,
                  child: Center(
                    child: AnimatedScale(
                      scale: _open ? 1.12 : 1,
                      duration: duration,
                      curve: Curves.easeOutCubic,
                      child: Material(
                        color: colors.primary,
                        shape: CircleBorder(
                          side: _focused
                              ? BorderSide(color: colors.onSurface, width: 2)
                              : BorderSide.none,
                        ),
                        child: SizedBox.square(
                          dimension: 44,
                          child: Icon(
                            Icons.arrow_upward_rounded,
                            color: colors.onPrimary,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Opens the other ways to send from the keyboard.
class _MenuIntent extends Intent {
  const _MenuIntent();
}
