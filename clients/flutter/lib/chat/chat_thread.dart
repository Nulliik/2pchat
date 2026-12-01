import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../l10n/app_localizations.dart';
import 'chat_store.dart';
import 'chat_view_model.dart';
import 'composer_style.dart';
import 'conversation_preferences.dart';
import 'message_bubble.dart';

class ChatThread extends StatefulWidget {
  const ChatThread({
    super.key,
    required this.conversation,
    required this.model,
    required this.onBack,
    this.preferences,
  });

  final Conversation conversation;
  final ChatViewModel model;
  final VoidCallback? onBack;
  final ConversationPreferences? preferences;

  @override
  State<ChatThread> createState() => _ChatThreadState();
}

class _ChatThreadState extends State<ChatThread> {
  final _draft = TextEditingController();
  final _scroll = ScrollController();
  bool _saving = false;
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
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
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
            ],
          ),
        ),
        const Divider(height: 1),
        Expanded(child: _history(context)),
        if (isReady)
          Container(
            decoration: BoxDecoration(
              border: Border(top: BorderSide(color: colors.outlineVariant)),
            ),
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
            child: Center(
              heightFactor: 1,
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 720),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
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
                          onChanged: (text) =>
                              widget.preferences?.updateDraft(_draftKey, text),
                          minLines: 1,
                          maxLines: 4,
                          maxLength: 4000,
                          readOnly: _saving,
                          textCapitalization: TextCapitalization.sentences,
                          decoration: composerDecoration(
                            context,
                            strings.messageHint,
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Padding(
                      padding: const EdgeInsets.only(bottom: 2),
                      child: ValueListenableBuilder<TextEditingValue>(
                        valueListenable: _draft,
                        builder: (context, draft, _) => IconButton.filled(
                          key: const ValueKey('save-message'),
                          tooltip: strings.saveMessage,
                          onPressed: !_saving && draft.text.trim().isNotEmpty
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
                            minimumSize: WidgetStatePropertyAll(Size(48, 48)),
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
        return MessageBubble(
          key: ValueKey(message.id),
          text: message.body,
          outgoing: true,
          time: message.time,
        );
      },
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
