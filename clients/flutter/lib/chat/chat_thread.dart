import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:path/path.dart' as path;

import '../messenger/file_transfer_files.dart';
import '../stickers/builtin_stickers.dart';

import 'package:material_ui/material_ui.dart';

import '../l10n/app_localizations.dart';
import 'chat_store.dart';
import 'chat_view_model.dart';
import 'composer_style.dart';
import 'conversation_preferences.dart';
import 'local_files.dart';
import 'message_bubble.dart';
import 'haptics.dart';

class ChatThread extends StatefulWidget {
  const ChatThread({
    super.key,
    required this.conversation,
    required this.model,
    required this.onBack,
    this.onSettings,
    this.preferences,
    this.files,
  });

  final Conversation conversation;
  final ChatViewModel model;
  final VoidCallback? onBack;
  final VoidCallback? onSettings;
  final ConversationPreferences? preferences;

  /// Where attachments are sealed; without the engine there is none, and
  /// nothing is attached.
  final LocalFileStore? files;

  @override
  State<ChatThread> createState() => _ChatThreadState();
}

class _ChatThreadState extends State<ChatThread> {
  final _draft = TextEditingController();
  final _scroll = ScrollController();
  bool _saving = false;
  bool _showStickers = false;
  bool _showAttachments = false;
  String get _draftKey =>
      ConversationPreferences.localKey(widget.conversation.id);

  @override
  void initState() {
    super.initState();
    unawaited(_restoreDraft());
  }

  Future<void> _restoreDraft() async {
    try {
      final saved = await widget.preferences?.draft(_draftKey);
      if (mounted && saved != null && _draft.text.isEmpty) _draft.text = saved;
    } catch (_) {
      if (mounted) {
        showChatError(context, AppLocalizations.of(context).saveError);
      }
    }
  }

  @override
  void dispose() {
    _draft.dispose();
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final submitted = _draft.text;
    final text = submitted.trim();
    final preferences = widget.preferences;
    final key = _draftKey;
    if (text.isEmpty || _saving) return;
    setState(() => _saving = true);
    try {
      await widget.model.saveMessage(widget.conversation.id, text);
      Haptics.done();
      preferences?.clearDraftIf(key, submitted);
      if (!mounted) return;
      if (_draft.text == submitted) _draft.clear();
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _scroll.hasClients) _scroll.jumpTo(0);
      });
    } on Exception {
      if (mounted) {
        showChatError(context, AppLocalizations.of(context).saveError);
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _attach({String mimeType = '*/*'}) async {
    if (_saving) return;
    final submitted = _draft.text;
    final store = widget.files;
    if (store == null) {
      showChatError(context, AppLocalizations.of(context).attachmentError);
      return;
    }
    setState(() => _saving = true);
    // Sealed but not recorded: removed again when saving fails.
    final pending = <String>[];
    var files = <ChosenFile>[];
    try {
      files = await chooseFiles(mimeType: mimeType);
      if (files.isEmpty) return;
      for (final (index, file) in files.indexed) {
        final extension = path.extension(file.name);
        final size = await File(file.path).length();
        final meta = await store.sealFile(file.path, file.name);
        pending.add(meta);
        final mime = switch (mimeType) {
          'image/*' => 'image/${extension.replaceFirst('.', '').toLowerCase()}',
          'video/*' => 'video/${extension.replaceFirst('.', '').toLowerCase()}',
          _ => 'application/octet-stream',
        };
        await widget.model.saveAttachment(
          widget.conversation.id,
          body: index == 0 ? submitted.trim() : '',
          attachmentMeta: meta,
          attachmentName: file.name,
          attachmentMimeType: mime,
          attachmentSize: size,
        );
        pending.remove(meta);
      }
      widget.preferences?.clearDraftIf(_draftKey, submitted);
      if (!mounted) return;
      if (_draft.text == submitted) _draft.clear();
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _scroll.hasClients) _scroll.jumpTo(0);
      });
    } on Exception {
      for (final meta in pending) {
        // A failed local save should not leave an orphan copy.
        await store.delete(meta).catchError((Object _) {});
      }
      if (mounted) {
        showChatError(context, AppLocalizations.of(context).attachmentError);
      }
    } finally {
      for (final file in files) {
        await file.discard();
      }
      if (mounted) setState(() => _saving = false);
    }
  }

  Widget _localAttachmentPanel(BuildContext context) {
    final strings = AppLocalizations.of(context);
    final actions = [
      (Icons.photo_library_outlined, strings.attachmentGallery, 'image/*'),
      (Icons.videocam_outlined, strings.video, 'video/*'),
      (Icons.emoji_emotions_outlined, strings.attachmentGif, 'image/*'),
      (Icons.insert_drive_file_outlined, strings.attachmentFile, '*/*'),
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
          child: _showAttachments
              ? Padding(
                  key: const ValueKey('local-attachment-panel'),
                  padding: const EdgeInsets.fromLTRB(8, 4, 8, 2),
                  child: SizedBox(
                    height: 82,
                    child: Row(
                      children: [
                        for (final (icon, label, mimeType) in actions)
                          Expanded(
                            child: _LocalAttachmentAction(
                              icon: icon,
                              label: label,
                              onTap: _saving
                                  ? null
                                  : () {
                                      setState(() => _showAttachments = false);
                                      _attach(mimeType: mimeType);
                                    },
                            ),
                          ),
                      ],
                    ),
                  ),
                )
              : const SizedBox(
                  key: ValueKey('local-attachment-panel-closed'),
                  height: 0,
                ),
        ),
      ),
    );
  }

  Future<void> _saveSticker(BuiltinSticker sticker) async {
    final submitted = _draft.text;
    final store = widget.files;
    if (store == null) {
      showChatError(context, AppLocalizations.of(context).attachmentError);
      return;
    }
    setState(() => _saving = true);
    String? pending;
    try {
      final bytes = await drawBuiltinSticker(sticker);
      final name = '${sticker.id}.png';
      pending = await store.sealData(bytes, name);
      await widget.model.saveAttachment(
        widget.conversation.id,
        body: submitted.trim(),
        attachmentMeta: pending,
        attachmentName: name,
        attachmentMimeType: 'image/png',
        attachmentSize: bytes.length,
      );
      pending = null;
      widget.preferences?.clearDraftIf(_draftKey, submitted);
      if (mounted && _draft.text == submitted) _draft.clear();
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _scroll.hasClients) _scroll.jumpTo(0);
      });
    } on Exception {
      if (pending case final meta?) {
        // A failed local save should not leave an orphan copy.
        await store.delete(meta).catchError((Object _) {});
      }
      if (mounted) {
        showChatError(context, AppLocalizations.of(context).attachmentError);
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _loadOlder() async {
    if (!await widget.model.loadOlder() && mounted) {
      showChatError(context, AppLocalizations.of(context).historyError);
    }
  }

  @override
  Widget build(BuildContext context) {
    final strings = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final model = widget.model;
    final isReady = !model.loadingMessages && !model.messagesFailed;
    return Column(
      children: [
        Material(
          color: colors.surface,
          child: Padding(
            padding: const EdgeInsetsDirectional.fromSTEB(12, 8, 16, 8),
            child: Row(
              children: [
                if (widget.onBack != null)
                  BackButton(
                    key: const ValueKey('back-to-chats'),
                    onPressed: widget.onBack,
                  ),
                ChatAvatar(conversation: widget.conversation),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        widget.conversation.title ?? strings.savedMessages,
                        style: theme.textTheme.titleMedium?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      Text(
                        strings.localOnly,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: colors.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
                if (widget.onSettings != null)
                  IconButton.filledTonal(
                    key: const ValueKey('thread-settings'),
                    tooltip: strings.settings,
                    onPressed: widget.onSettings,
                    icon: const Icon(Icons.settings_outlined),
                  ),
              ],
            ),
          ),
        ),
        const Divider(height: 1),
        Expanded(child: _history(context)),
        if (_showStickers)
          SizedBox(
            height: 190,
            child: GridView.builder(
              padding: const EdgeInsets.all(8),
              scrollDirection: Axis.horizontal,
              gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: 2,
                mainAxisSpacing: 8,
                crossAxisSpacing: 8,
              ),
              itemCount: builtinStickers.length,
              itemBuilder: (context, index) {
                final sticker = builtinStickers[index];
                return IconButton(
                  tooltip: sticker.emoji,
                  onPressed: _saving ? null : () => _saveSticker(sticker),
                  icon: Text(
                    sticker.emoji,
                    style: const TextStyle(fontSize: 28),
                  ),
                );
              },
            ),
          ),
        if (isReady)
          Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              _localAttachmentPanel(context),
              AnimatedSwitcher(
                duration: MediaQuery.disableAnimationsOf(context)
                    ? Duration.zero
                    : const Duration(milliseconds: 160),
                switchInCurve: Curves.easeOutCubic,
                switchOutCurve: Curves.easeInCubic,
                child: _saving
                    ? Padding(
                        key: const ValueKey('local-attachment-busy'),
                        padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
                        child: Row(
                          children: [
                            const SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            ),
                            const SizedBox(width: 10),
                            Text(
                              strings.attachmentSending,
                              style: Theme.of(context).textTheme.bodySmall,
                            ),
                          ],
                        ),
                      )
                    : const SizedBox.shrink(
                        key: ValueKey('local-attachment-idle'),
                      ),
              ),
              Container(
                decoration: BoxDecoration(
                  border: Border(top: BorderSide(color: colors.outlineVariant)),
                ),
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 12,
                ),
                child: Center(
                  heightFactor: 1,
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 720),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: [
                        ComposerSlot(
                          child: IconButton(
                            tooltip: strings.attachFile,
                            onPressed: _saving
                                ? null
                                : () {
                                    Haptics.select();
                                    setState(
                                      () =>
                                          _showAttachments = !_showAttachments,
                                    );
                                  },
                            icon: Icon(
                              _showAttachments
                                  ? Icons.close_rounded
                                  : Icons.attach_file_rounded,
                            ),
                          ),
                        ),
                        Expanded(
                          child: CallbackShortcuts(
                            bindings: {
                              const SingleActivator(
                                LogicalKeyboardKey.enter,
                                control: true,
                              ): _save,
                            },
                            child: TextField(
                              key: const ValueKey('message-input'),
                              controller: _draft,
                              onChanged: (text) => widget.preferences
                                  ?.updateDraft(_draftKey, text),
                              minLines: 1,
                              maxLines: 4,
                              maxLength: 4000,
                              readOnly: _saving,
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
                            tooltip: strings.stickers,
                            onPressed: _saving
                                ? null
                                : () {
                                    Haptics.select();
                                    setState(
                                      () => _showStickers = !_showStickers,
                                    );
                                  },
                            icon: const Icon(Icons.emoji_emotions_outlined),
                          ),
                        ),
                        ComposerSlot(
                          child: ValueListenableBuilder<TextEditingValue>(
                            valueListenable: _draft,
                            builder: (context, draft, _) => IconButton.filled(
                              key: const ValueKey('save-message'),
                              tooltip: strings.saveMessage,
                              onPressed:
                                  !_saving && draft.text.trim().isNotEmpty
                                  ? _save
                                  : null,
                              icon: _saving
                                  ? const SizedBox.square(
                                      dimension: 18,
                                      child: CircularProgressIndicator(
                                        strokeWidth: 2,
                                      ),
                                    )
                                  : const Icon(Icons.arrow_upward_rounded),
                              style: const ButtonStyle(
                                minimumSize: WidgetStatePropertyAll(
                                  Size(44, 44),
                                ),
                                maximumSize: WidgetStatePropertyAll(
                                  Size(44, 44),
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
            ],
          ),
      ],
    );
  }

  Widget _history(BuildContext context) {
    final strings = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final model = widget.model;
    if (model.loadingMessages) {
      return const Center(child: CircularProgressIndicator());
    }
    if (model.messagesFailed) {
      return Center(
        child: ChatLoadError(
          message: strings.historyError,
          retry: () => model.select(widget.conversation.id),
        ),
      );
    }
    final messages = model.messages;
    if (messages.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 64,
                height: 64,
                decoration: BoxDecoration(
                  color: colors.secondaryContainer,
                  borderRadius: BorderRadius.circular(24),
                ),
                child: Icon(
                  Icons.chat_bubble_outline_rounded,
                  color: colors.onSecondaryContainer,
                  size: 28,
                ),
              ),
              const SizedBox(height: 16),
              Text(
                strings.noMessages,
                style: theme.textTheme.titleMedium?.copyWith(
                  fontWeight: FontWeight.w700,
                ),
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 4),
              Text(
                strings.emptyThreadHint,
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: colors.onSurfaceVariant,
                ),
                textAlign: TextAlign.center,
              ),
            ],
          ),
        ),
      );
    }
    return ListView.builder(
      key: const ValueKey('message-list'),
      controller: _scroll,
      reverse: true,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
      itemCount: messages.length + (model.hasMore ? 1 : 0),
      itemBuilder: (context, index) {
        if (index == messages.length) {
          return Center(
            child: TextButton(
              onPressed: model.loadingOlder ? null : _loadOlder,
              child: Text(strings.loadOlder),
            ),
          );
        }
        final message = messages[index];
        final mime = message.attachmentMimeType ?? '';
        final name = Text(message.attachmentName ?? strings.attachmentError);
        final picture = switch ((message.attachmentMeta, widget.files)) {
          (final meta?, final files?) => _SealedPicture(
            key: ValueKey(meta),
            load: () => files.read(meta),
            fallback: name,
          ),
          // Not sealed yet: an earlier version's clear copy.
          _ when message.attachmentPath != null => Image.file(
            File(message.attachmentPath!),
            width: 220,
            height: 180,
            fit: BoxFit.cover,
            errorBuilder: (_, _, _) => name,
          ),
          _ => name,
        };
        final body = !message.hasAttachment
            ? null
            : mime.startsWith('image/')
            ? ClipRRect(borderRadius: BorderRadius.circular(12), child: picture)
            : Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(Icons.insert_drive_file_outlined),
                  const SizedBox(width: 8),
                  Flexible(
                    child: Text(
                      message.attachmentName ?? strings.attachmentFile,
                    ),
                  ),
                ],
              );
        return MessageBubble(
          key: ValueKey(message.id),
          text: message.body,
          outgoing: true,
          time: message.time,
          body: body,
        );
      },
    );
  }
}

/// A sealed picture, decoded at the size it is shown.
class _SealedPicture extends StatefulWidget {
  const _SealedPicture({super.key, required this.load, required this.fallback});

  final Future<Uint8List> Function() load;
  final Widget fallback;

  @override
  State<_SealedPicture> createState() => _SealedPictureState();
}

class _SealedPictureState extends State<_SealedPicture> {
  late final Future<Uint8List> _bytes = widget.load();

  @override
  Widget build(BuildContext context) => FutureBuilder(
    future: _bytes,
    builder: (context, snapshot) {
      if (snapshot.hasError) return widget.fallback;
      final bytes = snapshot.data;
      if (bytes == null) return const SizedBox(width: 220, height: 180);
      return Image.memory(
        bytes,
        width: 220,
        height: 180,
        fit: BoxFit.cover,
        cacheWidth: (220 * MediaQuery.devicePixelRatioOf(context)).ceil(),
        errorBuilder: (_, _, _) => widget.fallback,
      );
    },
  );
}

class _LocalAttachmentAction extends StatelessWidget {
  const _LocalAttachmentAction({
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

class ChatAvatar extends StatelessWidget {
  const ChatAvatar({super.key, required this.conversation});

  final Conversation conversation;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final title = conversation.title;
    return CircleAvatar(
      backgroundColor: colors.tertiaryContainer,
      foregroundColor: colors.onTertiaryContainer,
      child: title == null
          ? const Icon(Icons.bookmark_border_rounded, size: 22)
          : Text(
              title.characters.first.toUpperCase(),
              maxLines: 1,
              style: const TextStyle(fontWeight: FontWeight.w600),
            ),
    );
  }
}

class ChatLoadError extends StatelessWidget {
  const ChatLoadError({super.key, required this.message, required this.retry});

  final String message;
  final VoidCallback retry;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.all(16),
    child: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(message, textAlign: TextAlign.center),
        TextButton(
          onPressed: retry,
          child: Text(AppLocalizations.of(context).retry),
        ),
      ],
    ),
  );
}

void showChatError(BuildContext context, String message) {
  ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(
      SnackBar(
        behavior: SnackBarBehavior.floating,
        margin: const EdgeInsets.fromLTRB(16, 0, 16, 80),
        content: Text(message),
      ),
    );
}
