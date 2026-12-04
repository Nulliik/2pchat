import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:twopchat_preview/chat/message_bubble.dart';
import 'package:twopchat_preview/messenger/message_actions.dart';

Widget _app(Widget child) => MaterialApp(home: Scaffold(body: child));

void main() {
  testWidgets('the picker marks chosen reactions and offers more', (
    tester,
  ) async {
    final picked = <String>[];
    await tester.pumpWidget(
      _app(ReactionPicker(selected: const {'👍', '🍌'}, onPick: picked.add)),
    );
    bool chosen(String emoji) =>
        tester
            .widget<IconButton>(find.byKey(ValueKey('reaction-$emoji')))
            .isSelected ??
        false;
    expect(chosen('👍'), isTrue);
    expect(chosen('❤️'), isFalse);
    // One chosen from the others is there to take back.
    expect(chosen('🍌'), isTrue);
    expect(find.byKey(const ValueKey('reaction-🎉')), findsNothing);
    await tester.tap(find.byKey(const ValueKey('reaction-more')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('reaction-🎉')));
    await tester.tap(find.byKey(const ValueKey('reaction-👍')));
    expect(picked, ['🎉', '👍']);
    expect(messageReactions.length + moreReactions.length, greaterThan(40));
    expect(
      {...messageReactions, ...moreReactions}.length,
      messageReactions.length + moreReactions.length,
    );
  });

  testWidgets('reactions under a message are counted and toggled by a tap', (
    tester,
  ) async {
    final chips = reactionChips([
      (emoji: '👍', mine: false),
      (emoji: '❤️', mine: true),
      (emoji: '👍', mine: true),
    ]);
    expect(chips, [
      (emoji: '👍', count: 2, mine: true),
      (emoji: '❤️', count: 1, mine: true),
    ]);
    final tapped = <String>[];
    await tester.pumpWidget(
      _app(
        MessageBubble(
          text: 'hi',
          outgoing: false,
          chips: chips,
          onReaction: tapped.add,
        ),
      ),
    );
    expect(find.text('👍 2'), findsOneWidget);
    expect(find.text('❤️'), findsOneWidget);
    await tester.tap(find.text('👍 2'));
    expect(tapped, ['👍']);
  });
}
