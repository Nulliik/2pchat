import 'dart:io';

import 'package:flutter/foundation.dart';

import 'chat_store.dart';
import 'local_files.dart';

class ChatViewModel extends ChangeNotifier {
  ChatViewModel(this._store);

  final ChatStore _store;
  List<Conversation> _conversations = const [];
  List<ChatMessage> _messages = const [];
  int _selectionVersion = 0;
  int? _activeId;
  bool _disposed = false;
  bool _loadingConversations = true;
  bool _loadingMessages = false;
  bool _loadingOlder = false;
  bool _conversationsFailed = false;
  bool _messagesFailed = false;
  bool _hasMore = false;

  List<Conversation> get conversations => _conversations;
  List<ChatMessage> get messages => _messages;
  int? get activeId => _activeId;
  bool get loadingConversations => _loadingConversations;
  bool get loadingMessages => _loadingMessages;
  bool get loadingOlder => _loadingOlder;
  bool get conversationsFailed => _conversationsFailed;
  bool get messagesFailed => _messagesFailed;
  bool get hasMore => _hasMore;

  Future<void> loadConversations() async {
    _loadingConversations = true;
    _conversationsFailed = false;
    notifyListeners();
    try {
      final conversations = await _store.listConversations();
      if (_disposed) return;
      _conversations = List.unmodifiable(conversations);
    } on Exception {
      _conversationsFailed = true;
    } finally {
      _loadingConversations = false;
      if (!_disposed) notifyListeners();
    }
    if (!_disposed && _activeId == null && _conversations.isNotEmpty) {
      await select(_conversations.first.id);
    }
  }

  Future<Conversation> createConversation(String title) async {
    final conversation = await _store.createConversation(title);
    if (!_disposed) {
      _setConversations([..._conversations, conversation]);
      notifyListeners();
    }
    return conversation;
  }

  Future<void> select(int conversationId) async {
    final version = ++_selectionVersion;
    _activeId = conversationId;
    _messages = const [];
    _hasMore = false;
    _loadingOlder = false;
    _messagesFailed = false;
    _loadingMessages = true;
    notifyListeners();
    try {
      final page = await _store.readMessages(conversationId);
      if (!_current(version)) return;
      final messages = {
        for (final message in page.messages) message.id: message,
      };
      for (final message in _messages) {
        messages[message.id] = message;
      }
      _messages = List.unmodifiable(
        messages.values.toList()..sort((a, b) => b.id.compareTo(a.id)),
      );
      _hasMore = page.hasMore;
    } on Exception {
      if (_current(version)) _messagesFailed = true;
    } finally {
      if (_current(version)) {
        _loadingMessages = false;
        notifyListeners();
      }
    }
  }

  Future<bool> loadOlder() async {
    final conversationId = _activeId;
    if (conversationId == null ||
        !_hasMore ||
        _loadingOlder ||
        _messages.isEmpty) {
      return true;
    }
    final version = _selectionVersion;
    _loadingOlder = true;
    notifyListeners();
    try {
      final page = await _store.readMessages(
        conversationId,
        beforeId: _messages.last.id,
      );
      if (_current(version)) {
        _messages = List.unmodifiable([..._messages, ...page.messages]);
        _hasMore = page.hasMore;
      }
      return true;
    } on Exception {
      return false;
    } finally {
      if (_current(version)) {
        _loadingOlder = false;
        notifyListeners();
      }
    }
  }

  Future<void> saveMessage(int conversationId, String text) async {
    final message = await _store.appendMessage(conversationId, text);
    if (_disposed) return;
    _setConversations([
      for (final conversation in _conversations)
        if (conversation.id == conversationId &&
            message.id > (conversation.lastMessage?.id ?? 0))
          conversation.withMessage(message)
        else
          conversation,
    ]);
    if (_activeId == conversationId &&
        !_messages.any((item) => item.id == message.id)) {
      _messages = List.unmodifiable(
        [..._messages, message]..sort((a, b) => b.id.compareTo(a.id)),
      );
    }
    notifyListeners();
  }

  /// Seals the attachments that an earlier version kept in the clear, and
  /// removes the clear copies. One that fails stays for the next time.
  Future<void> sealLegacyAttachments(LocalFileStore files) async {
    var sealed = false;
    for (final item in await _store.legacyAttachments()) {
      final clear = File(item.path);
      try {
        final meta = await clear.exists()
            ? await files.sealFile(item.path, item.name)
            : null;
        await _store.sealAttachment(item.messageId, meta);
        sealed = true;
        if (meta != null) await clear.delete();
      } catch (_) {
        // Tried again at the next start.
      }
    }
    final active = _activeId;
    if (sealed && !_disposed && active != null) await select(active);
  }

  Future<void> saveAttachment(
    int conversationId, {
    required String body,
    required String attachmentMeta,
    required String attachmentName,
    required String attachmentMimeType,
    required int attachmentSize,
  }) async {
    final message = await _store.appendAttachment(
      conversationId,
      body: body,
      attachmentMeta: attachmentMeta,
      attachmentName: attachmentName,
      attachmentMimeType: attachmentMimeType,
      attachmentSize: attachmentSize,
    );
    if (_disposed) return;
    _setConversations([
      for (final conversation in _conversations)
        if (conversation.id == conversationId &&
            message.id > (conversation.lastMessage?.id ?? 0))
          conversation.withMessage(message)
        else
          conversation,
    ]);
    if (_activeId == conversationId &&
        !_messages.any((item) => item.id == message.id)) {
      _messages = List.unmodifiable(
        [..._messages, message]..sort((a, b) => b.id.compareTo(a.id)),
      );
    }
    notifyListeners();
  }

  void _setConversations(List<Conversation> conversations) {
    conversations.sort((first, second) {
      final byMessage = (second.lastMessage?.id ?? 0).compareTo(
        first.lastMessage?.id ?? 0,
      );
      return byMessage == 0 ? second.id.compareTo(first.id) : byMessage;
    });
    _conversations = List.unmodifiable(conversations);
  }

  bool _current(int version) => !_disposed && version == _selectionVersion;

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}
