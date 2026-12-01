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
  const ChatMessage({required this.id, required this.body, required this.time});

  final int id;
  final String body;
  final DateTime time;
}

typedef MessagePage = ({List<ChatMessage> messages, bool hasMore});

abstract interface class ChatStore {
  Future<List<Conversation>> listConversations();
  Future<Conversation> createConversation(String title);
  Future<MessagePage> readMessages(int conversationId, {int? beforeId});
  Future<ChatMessage> appendMessage(int conversationId, String text);
  Future<void> close();
}
