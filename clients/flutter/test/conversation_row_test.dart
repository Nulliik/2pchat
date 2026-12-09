import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:twopchat_preview/chat/conversation_row.dart';
import 'package:twopchat_preview/theme/twopchat_theme.dart';

void main() {
  testWidgets('unread and pinned chats have clear, compact signals', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(320, 600));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(
      MaterialApp(
        theme: twopchatTheme(Brightness.dark),
        home: Scaffold(
          body: ListView(
            children: [
              ConversationRow(
                title: 'Unread chat with a long title',
                preview: 'A message that should remain a single compact row',
                avatar: const CircleAvatar(child: Text('U')),
                unread: 2,
                pinned: true,
                onTap: () {},
              ),
              ConversationRow(
                title: 'Regular chat',
                preview: 'An ordinary preview',
                avatar: const CircleAvatar(child: Text('R')),
                onTap: () {},
              ),
            ],
          ),
        ),
      ),
    );

    expect(tester.takeException(), isNull);
    expect(find.byIcon(Icons.push_pin_rounded), findsOneWidget);
    expect(find.text('2'), findsOneWidget);
    final titles = tester.widgetList<Text>(find.byType(Text));
    final unreadTitle = titles.firstWhere(
      (text) => text.data == 'Unread chat with a long title',
    );
    final regularTitle = titles.firstWhere(
      (text) => text.data == 'Regular chat',
    );
    expect(unreadTitle.style?.fontWeight, FontWeight.w700);
    expect(regularTitle.style?.fontWeight, FontWeight.w500);
  });
}
