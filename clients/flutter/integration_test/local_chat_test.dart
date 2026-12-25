import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as path;
import 'package:twopchat_preview/chat/sqlite_chat_store.dart';
import 'package:twopchat_preview/main.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('creates a local conversation and saves a message', (
    tester,
  ) async {
    final directory = await Directory.systemTemp.createTemp(
      '2pchat-integration-',
    );
    final databasePath = path.join(directory.path, 'preview.sqlite3');
    await tester.pumpWidget(
      TwopchatApp(openStore: () => SqliteChatStore.open(databasePath)),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('new-chat')));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('chat-name')),
      'Build notes',
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('create-chat')));
    await tester.pumpAndSettle();

    await tester.enterText(
      find.byKey(const ValueKey('message-input')),
      'Persist this message',
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('save-message')));
    await tester.pumpAndSettle();
    expect(
      find.byWidgetPredicate(
        (widget) =>
            widget is SelectableText && widget.data == 'Persist this message',
      ),
      findsOneWidget,
    );
    final editor = tester.widget<TextField>(
      find.byKey(const ValueKey('message-input')),
    );
    expect(editor.controller!.text, isEmpty);

    final back = find.byKey(const ValueKey('back-to-chats'));
    if (back.evaluate().isNotEmpty) {
      await tester.tap(back);
      await tester.pumpAndSettle();
    }
    await tester.tap(find.byKey(const ValueKey('chat-1')));
    await tester.pumpAndSettle();
    expect(
      find.byWidgetPredicate(
        (widget) =>
            widget is SelectableText && widget.data == 'Persist this message',
      ),
      findsNothing,
    );
  });
}
