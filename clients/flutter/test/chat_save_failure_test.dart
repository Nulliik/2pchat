import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:twopchat_preview/chat/chat_store.dart';
import 'package:twopchat_preview/main.dart';

void main() {
  testWidgets('retains the draft when writing fails and clears it on retry', (
    tester,
  ) async {
    final store = _FailOnceStore();
    await tester.pumpWidget(TwopchatApp(openStore: () async => store));
    await tester.pumpAndSettle();

    final input = find.byKey(const ValueKey('message-input'));
    final save = find.byKey(const ValueKey('save-message'));
    await tester.enterText(input, 'Keep this draft');
    await tester.pumpAndSettle();
    await tester.tap(save);
    await tester.pumpAndSettle();

    expect(tester.widget<TextField>(input).controller!.text, 'Keep this draft');
    expect(find.byType(SelectableText), findsNothing);
    expect(find.byType(SnackBar), findsOneWidget);

    await tester.tap(save);
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(input).controller!.text, isEmpty);
    expect(find.byType(SelectableText), findsOneWidget);
    expect(store.writeAttempts, 2);
  });
}

class _FailOnceStore implements ChatStore {
  int writeAttempts = 0;

  @override
  Future<List<Conversation>> listConversations() async => const [
    Conversation(id: 1, title: null, lastMessage: null),
  ];

  @override
  Future<MessagePage> readMessages(int conversationId, {int? beforeId}) async =>
      (messages: const <ChatMessage>[], hasMore: false);

  @override
  Future<ChatMessage> appendMessage(int conversationId, String text) async {
    if (++writeAttempts == 1) throw Exception('Test write failure');
    return ChatMessage(id: 1, body: text, time: DateTime.utc(2026));
  }

  @override
  Future<ChatMessage> appendAttachment(
    int conversationId, {
    required String body,
    required String attachmentMeta,
    required String attachmentName,
    required String attachmentMimeType,
    required int attachmentSize,
  }) => throw UnsupportedError('Attachments are not used by this test');

  @override
  Future<List<LegacyAttachment>> legacyAttachments() async => const [];

  @override
  Future<void> sealAttachment(int messageId, String? meta) async {}

  @override
  Future<Conversation> createConversation(String title) =>
      throw UnsupportedError('This test opens the saved messages conversation');

  @override
  Future<void> close() async {}
}
