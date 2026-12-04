class Conversation {
  const Conversation({
    required this.id,
    required this.title,
    required this.lastMessage,
  });

  final int id;
  final String? title;
  final ChatMessage? lastMessage;

  Conversation withMessage(ChatMessage message) =>
      Conversation(id: id, title: title, lastMessage: message);
}

class ChatMessage {
  const ChatMessage({
    required this.id,
    required this.body,
    required this.time,
    this.attachmentMeta,
    this.attachmentPath,
    this.attachmentName,
    this.attachmentMimeType,
    this.attachmentSize,
  });

  final int id;
  final String body;
  final DateTime time;

  /// The engine's metadata of the sealed copy, with its key.
  final String? attachmentMeta;

  /// A clear copy that an earlier version kept; sealed once the engine runs.
  final String? attachmentPath;
  final String? attachmentName;
  final String? attachmentMimeType;
  final int? attachmentSize;

  bool get hasAttachment =>
      attachmentMeta != null ||
      attachmentPath != null ||
      attachmentName != null;
}

typedef MessagePage = ({List<ChatMessage> messages, bool hasMore});

/// An attachment still kept in the clear by an earlier version.
typedef LegacyAttachment = ({int messageId, String path, String name});

abstract interface class ChatStore {
  Future<List<Conversation>> listConversations();
  Future<Conversation> createConversation(String title);
  Future<MessagePage> readMessages(int conversationId, {int? beforeId});
  Future<ChatMessage> appendMessage(int conversationId, String text);
  Future<ChatMessage> appendAttachment(
    int conversationId, {
    required String body,
    required String attachmentMeta,
    required String attachmentName,
    required String attachmentMimeType,
    required int attachmentSize,
  });

  /// Attachments that are still clear copies.
  Future<List<LegacyAttachment>> legacyAttachments();

  /// Records the sealed copy of a clear one, or with null that it is gone.
  Future<void> sealAttachment(int messageId, String? meta);
  Future<void> close();
}
