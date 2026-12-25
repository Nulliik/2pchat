import 'dart:convert';
import 'dart:io';

import 'package:flutter/gestures.dart' show kSecondaryMouseButton;
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as path;
import 'package:twopchat_preview/chat/chat_workspace.dart';
import 'package:twopchat_preview/chat/conversation_preferences.dart';
import 'package:twopchat_preview/chat/sqlite_chat_store.dart';
import 'package:twopchat_preview/l10n/app_localizations.dart';
import 'package:twopchat_preview/messenger/contact_chat_page.dart';
import 'package:twopchat_preview/messenger/contact_chat_title.dart';
import 'package:twopchat_preview/messenger/contact_history.dart';
import 'package:twopchat_preview/messenger/messenger_hub.dart';
import 'package:twopchat_preview/peer/peer_message_store.dart';
import 'package:twopchat_preview/profile/preview_profile.dart';

final _olga = base64Encode(List.filled(32, 7));
final _ivan = base64Encode(List.filled(32, 8));
final _olgaRow = find.byKey(ValueKey('peer-$_olga'));
final _ivanRow = find.byKey(ValueKey('peer-$_ivan'));
final _draft = find.byKey(const ValueKey('contact-draft'));
final _latest = find.byKey(const ValueKey('contact-latest'));

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('draft and pinned chat survive reopening the workspace', (
    tester,
  ) async {
    final fixture = await _Fixture.open(tester);
    await fixture.hub.store.receive(
      _olga,
      PeerMessageStore.newId(),
      'Recent message',
    );
    await fixture.hub.reloadContacts();
    await fixture.mount(tester);
    expect(
      tester.getTopLeft(find.byKey(const ValueKey('chat-1'))).dy,
      lessThan(tester.getTopLeft(_olgaRow).dy),
    );
    await tester.tap(_olgaRow);
    await tester.pumpAndSettle();
    await tester.enterText(_draft, 'Unsent text for Olga');
    await tester.tap(_ivanRow);
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(_draft).controller!.text, isEmpty);
    expect(
      find.descendant(of: _olgaRow, matching: find.text('Draft')),
      findsOneWidget,
    );
    await tester.tap(_olgaRow);
    await tester.pumpAndSettle();
    expect(
      tester.widget<TextField>(_draft).controller!.text,
      'Unsent text for Olga',
    );

    await tester.tap(_ivanRow, buttons: kSecondaryMouseButton);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Pin chat'));
    await tester.pumpAndSettle();
    expect(
      tester.getTopLeft(_ivanRow).dy,
      lessThan(tester.getTopLeft(_olgaRow).dy),
    );

    await tester.longPress(_ivanRow);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Mute notifications'));
    await tester.pumpAndSettle();
    expect(fixture.hub.isMuted(_ivan), isTrue);

    final preferences = tester
        .widget<ContactChatPage>(find.byType(ContactChatPage))
        .preferences;
    await preferences.flush();
    final key = ConversationPreferences.peerKey(_olga);
    final file = File(
      path.join(
        fixture.directory.path,
        'conversation-preferences',
        '$key.draft',
      ),
    );
    expect(await file.exists(), isTrue);
    expect(await file.readAsString(), isNot(contains('Unsent text for Olga')));

    await tester.pumpWidget(const SizedBox.shrink());
    await fixture.mount(tester);
    expect(
      tester.getTopLeft(_ivanRow).dy,
      lessThan(tester.getTopLeft(_olgaRow).dy),
    );
    await tester.tap(_olgaRow);
    await tester.pumpAndSettle();
    expect(
      tester.widget<TextField>(_draft).controller!.text,
      'Unsent text for Olga',
    );
    await tester.tap(find.byKey(const ValueKey('contact-send')));
    await tester.pumpAndSettle();
    final reopened = tester
        .widget<ContactChatPage>(find.byType(ContactChatPage))
        .preferences;
    await reopened.flush();
    expect(await file.exists(), isFalse);
    expect(tester.widget<TextField>(_draft).controller!.text, isEmpty);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('search, shared items and swipe use the original thread', (
    tester,
  ) async {
    final fixture = await _Fixture.open(tester);
    final hub = fixture.hub;
    Future<PeerMessage> receive(String text) async =>
        (await hub.store.receive(_olga, PeerMessageStore.newId(), text))!;
    final target = await receive(
      'Needle in history https://example.test/guide.',
    );
    await hub.store.receiveFile(
      _olga,
      PeerMessageStore.newId(),
      jsonEncode({'file_name': 'field-guide.pdf', 'file_size': 4096}),
      FileState.offered,
    );
    final photo = (await hub.store.receiveFile(
      _olga,
      PeerMessageStore.newId(),
      jsonEncode({'file_name': 'site-photo.png', 'file_size': 4096}),
      FileState.offered,
    )).message!;
    for (var index = 0; index < 47; index++) {
      await receive('Following message $index');
    }
    await hub.pin(_olga, target);
    await hub.reloadContacts();
    await fixture.mount(tester);
    await tester.tap(_olgaRow);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('contact-search')));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('message-search')),
      'Needle',
    );
    await tester.pump(const Duration(milliseconds: 450));
    await tester.pumpAndSettle();
    await tester.tap(find.text(target.text));
    await tester.pumpAndSettle();
    final match = find.byKey(ValueKey(target.sequence));
    expect(tester.widget<SwipeReply>(match).highlighted, isTrue);
    expect(_latest, findsOneWidget);

    final newest = await receive('A new message while browsing');
    await hub.reloadContacts();
    await tester.pumpAndSettle();
    expect(
      find.descendant(of: _latest, matching: find.text('1')),
      findsOneWidget,
    );
    await tester.tap(_latest);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('contact-pinned')));
    await tester.pumpAndSettle();
    expect(tester.widget<SwipeReply>(match).highlighted, isTrue);
    await tester.tap(_latest);
    await tester.pumpAndSettle();
    await tester.drag(
      find.byKey(ValueKey(newest.sequence)),
      const Offset(280, 0),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('contact-target')), findsOneWidget);

    await tester.tap(find.byType(ContactChatTitle));
    await tester.pumpAndSettle();
    // Pictures are a grid of tiles.
    expect(
      find.descendant(
        of: find.byType(TabBarView),
        matching: find.byKey(ValueKey(photo.sequence)),
      ),
      findsOneWidget,
    );
    await tester.tap(find.text('Files'));
    await tester.pumpAndSettle();
    expect(find.text('field-guide.pdf'), findsOneWidget);
    await tester.tap(find.text('Links'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('https://example.test/guide'));
    await tester.pumpAndSettle();
    expect(tester.widget<SwipeReply>(match).highlighted, isTrue);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}

class _Fixture {
  const _Fixture(this.directory, this.hub, this.store);

  final Directory directory;
  final MessengerHub hub;
  final SqliteChatStore store;

  static Future<_Fixture> open(WidgetTester tester) async {
    final directory = await Directory.systemTemp.createTemp(
      '2pchat-experience-',
    );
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
    await tester.binding.setSurfaceSize(const Size(1100, 760));
    await hub.saveContact(_olga, 'Olga');
    await hub.saveContact(_ivan, 'Ivan');
    return _Fixture(directory, hub, store);
  }

  Future<void> mount(WidgetTester tester) async {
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
  }
}

class _TestProfile extends PreviewProfile {
  const _TestProfile(this.folder);

  final Directory folder;

  @override
  Future<Directory> directory() async => folder;
}
