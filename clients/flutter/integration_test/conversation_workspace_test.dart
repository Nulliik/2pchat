import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as path;
import 'package:twopchat_preview/chat/chat_workspace.dart';
import 'package:twopchat_preview/chat/sqlite_chat_store.dart';
import 'package:twopchat_preview/l10n/app_localizations.dart';
import 'package:twopchat_preview/messenger/contact_chat_title.dart';
import 'package:twopchat_preview/messenger/messenger_hub.dart';
import 'package:twopchat_preview/profile/preview_profile.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('contact inbox and thread follow the available width', (
    tester,
  ) async {
    final directory = await Directory.systemTemp.createTemp('2pchat-inbox-');
    final hub = await MessengerHub.open(_TestProfile(directory));
    final store = await SqliteChatStore.open(
      path.join(directory.path, 'workspace.sqlite3'),
    );
    addTearDown(() async {
      await store.close();
      await hub.close();
      await directory.delete(recursive: true);
    });
    addTearDown(() => tester.binding.setSurfaceSize(null));
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);

    final olga = base64Encode(List.filled(32, 5));
    final ivan = base64Encode(List.filled(32, 6));
    await hub.saveContact(olga, 'Olga');
    await hub.saveContact(ivan, 'Ivan');
    final notes = await store.createConversation('Notes');
    await store.appendMessage(notes.id, 'Meet at the station');
    final olgaRow = find.byKey(ValueKey('peer-$olga'));
    final ivanRow = find.byKey(ValueKey('peer-$ivan'));
    final notesRow = find.byKey(ValueKey('chat-${notes.id}'));
    final draft = find.byKey(const ValueKey('contact-draft'));
    final search = find.byKey(const ValueKey('conversation-search'));

    await tester.binding.setSurfaceSize(const Size(1100, 760));
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: const [
          AppLocalizations.delegate,
          ...GlobalMaterialLocalizations.delegates,
        ],
        home: ChatWorkspace(store: store, hub: hub),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(olgaRow);
    await tester.pumpAndSettle();
    expect(draft, findsOneWidget);
    expect(ivanRow, findsOneWidget);
    expect(
      tester
          .widget<ListTile>(
            find.descendant(of: olgaRow, matching: find.byType(ListTile)),
          )
          .selected,
      isTrue,
    );
    await tester.tap(find.byType(ContactChatTitle));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('details-fingerprint')));
    await tester.pumpAndSettle();
    expect(find.text(olga), findsOneWidget);
    await tester.tap(find.widgetWithText(TextButton, 'Close'));
    await tester.pumpAndSettle();
    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();

    final olgaVoiceCallback = hub.voice.onHeard;
    expect(olgaVoiceCallback, isNotNull);
    await tester.tap(ivanRow);
    await tester.pumpAndSettle();
    expect(hub.voice.onHeard, isNotNull);
    expect(hub.voice.onHeard, isNot(olgaVoiceCallback));
    await tester.tap(olgaRow);
    await tester.pumpAndSettle();

    await tester.enterText(draft, 'Draft across resize');
    await tester.binding.setSurfaceSize(const Size(320, 640));
    tester.platformDispatcher.textScaleFactorTestValue = 1.4;
    await tester.pumpAndSettle();
    expect(olgaRow, findsNothing);
    expect(
      tester.widget<TextField>(draft).controller!.text,
      'Draft across resize',
    );

    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();
    expect(ivanRow, findsOneWidget);
    expect(draft, findsNothing);
    await tester.tap(find.byTooltip('Search'));
    await tester.pumpAndSettle();
    await tester.enterText(search, 'station');
    await tester.pumpAndSettle();
    expect(notesRow, findsOneWidget);
    expect(ivanRow, findsNothing);
    await tester.enterText(search, '  iVaN  ');
    await tester.pumpAndSettle();
    expect(olgaRow, findsNothing);
    expect(ivanRow, findsOneWidget);

    await tester.tap(ivanRow);
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(draft).controller!.text, isEmpty);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(draft, findsNothing);
    expect(ivanRow, findsOneWidget);
    expect(olgaRow, findsNothing);
    expect(
      tester
          .widget<EditableText>(
            find.descendant(of: search, matching: find.byType(EditableText)),
          )
          .controller
          .text,
      '  iVaN  ',
    );
    await tester.tap(find.byTooltip('Close'));
    await tester.pumpAndSettle();
    expect(olgaRow, findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
  });
}

class _TestProfile extends PreviewProfile {
  const _TestProfile(this.folder);

  final Directory folder;

  @override
  Future<Directory> directory() async => folder;
}
