import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:twopchat_preview/messenger/contact_history.dart';

void main() {
  for (final outgoing in [false, true]) {
    testWidgets('a pulled message moves a short way and answers once '
        '(outgoing: $outgoing)', (tester) async {
      final haptics = <String>[];
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'HapticFeedback.vibrate') {
            haptics.add(call.arguments as String);
          }
          return null;
        },
      );
      var replies = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SwipeReply(
              key: const ValueKey('m'),
              outgoing: outgoing,
              onReply: () => replies++,
              // Coloured, so the bubble itself takes the pointer.
              child: const ColoredBox(
                key: ValueKey('bubble'),
                color: Color(0xFF808080),
                child: SizedBox(width: 200, height: 60),
              ),
            ),
          ),
        ),
      );
      final bubble = find.byKey(const ValueKey('bubble'));
      final start = tester.getTopLeft(bubble).dx;
      final sign = outgoing ? -1.0 : 1.0;

      // A short pull does nothing.
      await tester.drag(bubble, Offset(15 * sign, 0));
      await tester.pumpAndSettle();
      expect(replies, 0);

      // A long one stops at the reach, answers once, then springs back.
      final gesture = await tester.startGesture(tester.getCenter(bubble));
      for (var i = 0; i < 20; i++) {
        await gesture.moveBy(Offset(25 * sign, 0));
        await tester.pump();
      }
      final moved = (tester.getTopLeft(bubble).dx - start) * sign;
      expect(moved, greaterThan(SwipeReply.trigger));
      expect(moved, lessThanOrEqualTo(SwipeReply.reach));
      await gesture.up();
      await tester.pumpAndSettle();
      expect(replies, 1);
      expect(haptics, hasLength(1));
      expect(tester.getTopLeft(bubble).dx, start);
    });
  }
}
