import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:twopchat_preview/messenger/contact_history.dart';

void main() {
  testWidgets('reply swipe follows message side and triggers reply', (
    tester,
  ) async {
    var replies = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Column(
            children: [
              SwipeReply(
                key: const ValueKey('incoming'),
                onReply: () => replies++,
                child: const Text('Incoming'),
              ),
              SwipeReply(
                key: const ValueKey('outgoing'),
                outgoing: true,
                onReply: () => replies++,
                child: const Text('Outgoing'),
              ),
            ],
          ),
        ),
      ),
    );
    final dismissibles = tester.widgetList<Dismissible>(
      find.byType(Dismissible),
    );
    expect(dismissibles.map((item) => item.direction), [
      DismissDirection.startToEnd,
      DismissDirection.endToStart,
    ]);

    await tester.drag(find.text('Incoming'), const Offset(250, 0));
    await tester.pumpAndSettle();
    expect(replies, 1);
    await tester.drag(find.text('Outgoing'), const Offset(-250, 0));
    await tester.pumpAndSettle();
    expect(replies, 2);
    expect(find.text('Incoming'), findsOneWidget);
    expect(find.text('Outgoing'), findsOneWidget);
  });
}
