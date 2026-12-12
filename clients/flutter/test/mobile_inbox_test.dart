import 'package:twopchat_preview/chat/chat_workspace.dart';
import 'package:flutter/services.dart';
import 'package:twopchat_preview/messenger/address_search.dart';
import 'package:twopchat_preview/messenger/messenger_hub.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:twopchat_preview/chat/attachment_panel.dart';
import 'package:twopchat_preview/chat/chat_sidebar.dart';
import 'package:twopchat_preview/chat/chat_store.dart';
import 'package:twopchat_preview/chat/chat_view_model.dart';
import 'package:twopchat_preview/chat/conversation_preferences.dart';
import 'package:twopchat_preview/l10n/app_localizations.dart';
import 'package:twopchat_preview/theme/twopchat_theme.dart';

class _Hub extends Fake implements MessengerHub {}

class _Store extends Fake implements ChatStore {
  @override
  Future<List<Conversation>> listConversations() async => const [
    Conversation(id: 1, title: null, lastMessage: null),
    Conversation(id: 2, title: 'Планы', lastMessage: null),
  ];

  @override
  Future<MessagePage> readMessages(int conversationId, {int? beforeId}) async =>
      (messages: const <ChatMessage>[], hasMore: false);
}

void main() {
  Future<void> narrow(WidgetTester t, Widget body) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(320, 400);
    addTearDown(t.view.resetPhysicalSize);
    addTearDown(t.view.resetDevicePixelRatio);
    await t.pumpWidget(
      MaterialApp(
        locale: const Locale('ru'),
        localizationsDelegates: const [
          AppLocalizations.delegate,
          ...GlobalMaterialLocalizations.delegates,
        ],
        supportedLocales: AppLocalizations.supportedLocales,
        theme: twopchatTheme(Brightness.light),
        home: MediaQuery(
          data: const MediaQueryData(
            size: Size(320, 400),
            textScaler: TextScaler.linear(1.4),
          ),
          child: Scaffold(body: body),
        ),
      ),
    );
    await t.pumpAndSettle();
  }

  testWidgets('inbox adapts to phone and desktop windows', (t) async {
    addTearDown(t.view.resetPhysicalSize);
    addTearDown(t.view.resetDevicePixelRatio);
    final store = _Store();
    for (final (width, height, ratio) in [
      (390, 844, 3),
      (430, 932, 3),
      (1024, 640, 1),
      (1366, 768, 1),
      (1920, 1080, 1),
    ]) {
      t.view.devicePixelRatio = ratio.toDouble();
      t.view.physicalSize = Size(
        (width * ratio).toDouble(),
        (height * ratio).toDouble(),
      );
      await t.pumpWidget(
        MaterialApp(
          locale: const Locale('ru'),
          localizationsDelegates: const [
            AppLocalizations.delegate,
            ...GlobalMaterialLocalizations.delegates,
          ],
          supportedLocales: AppLocalizations.supportedLocales,
          theme: twopchatTheme(Brightness.light),
          home: ChatWorkspace(store: store),
        ),
      );
      await t.pumpAndSettle();
      final list = t.getSize(find.byType(ConversationList)).width;
      final field = find.byKey(const ValueKey('message-input'));
      if (width < 760) {
        expect(list, width);
        expect(field, findsNothing);
      } else {
        expect(list, inInclusiveRange(280, 420));
        expect(t.getSize(field).width, lessThan(960));
      }
      expect(t.takeException(), isNull);
    }
  });

  testWidgets('a search can be cleared or closed without losing the list', (
    t,
  ) async {
    final model = ChatViewModel(_Store());
    final prefs = ConversationPreferences(null);
    addTearDown(model.dispose);
    addTearDown(prefs.dispose);
    await model.loadConversations();
    await narrow(
      t,
      ConversationList(
        model: model,
        preferences: prefs,
        wide: false,
        onOpen: (_) {},
        onCreate: null,
        onFind: () {},
        onOpenPeer: (_) {},
        network: const [],
        onNewGroup: () {},
      ),
    );
    expect(find.text('Чаты'), findsOneWidget);
    await t.tap(find.byIcon(Icons.search_rounded));
    await t.pumpAndSettle();
    final input = find.byKey(const ValueKey('conversation-search'));
    await t.enterText(input, '  плАН ');
    await t.pumpAndSettle();
    expect(find.byKey(const ValueKey('chat-1')), findsNothing);
    expect(find.text('Планы'), findsOneWidget);
    await t.enterText(input, 'нет совпадений');
    await t.pumpAndSettle();
    await t.tap(find.byIcon(Icons.close_rounded));
    await t.pumpAndSettle();
    expect(t.widget<TextField>(input).controller!.text, isEmpty);
    expect(find.byKey(const ValueKey('chat-1')), findsOneWidget);
    await t.tap(find.byIcon(Icons.arrow_back_rounded));
    await t.pumpAndSettle();
    expect(input, findsNothing);
    expect(find.text('Планы'), findsOneWidget);
  });

  testWidgets('many requests leave the last chat reachable', (t) async {
    final model = ChatViewModel(_Store());
    final prefs = ConversationPreferences(null);
    addTearDown(model.dispose);
    addTearDown(prefs.dispose);
    await model.loadConversations();
    await narrow(
      t,
      ConversationList(
        model: model,
        preferences: prefs,
        wide: false,
        onOpen: (_) {},
        onCreate: null,
        onFind: () {},
        onOpenPeer: (_) {},
        network: const [],
        requests: List.generate(14, (i) => 'contact-fingerprint-$i'),
        onRequest: (_) {},
      ),
    );
    await t.scrollUntilVisible(find.text('Планы'), 250);
    expect(find.text('Планы').hitTestable(), findsOneWidget);
  });

  testWidgets('all attachment types remain reachable at large text size', (
    t,
  ) async {
    String? selected;
    await narrow(
      t,
      AttachmentPanel(
        actions: [
          for (final name in ['Галерея', 'Видео', 'GIF', 'Файл', 'Опрос'])
            (
              icon: Icons.attach_file,
              label: name,
              onTap: () {
                selected = name;
              },
            ),
        ],
      ),
    );
    await t.ensureVisible(find.text('Опрос'));
    await t.pumpAndSettle();
    await t.tap(find.text('Опрос'));
    expect(selected, 'Опрос');
    expect(t.takeException(), isNull);
  });

  testWidgets('only a paste tap reads the clipboard and search stays manual', (
    t,
  ) async {
    const address = 'Анна#a1b2c3d4-e5f6-a7b8-c9d0';
    var reads = 0;
    final messenger = t.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method != 'Clipboard.getData') return null;
      reads++;
      return {'text': '  $address  '};
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
    );
    await narrow(
      t,
      SingleChildScrollView(
        child: AddressSearchCard(
          hub: _Hub(),
          searches: const [],
          onFound: (_, _, _) => fail('unexpected search'),
        ),
      ),
    );
    final field = t
        .widget<TextField>(find.byKey(const ValueKey('search-address')))
        .controller!;
    FilledButton button() => t.widget<FilledButton>(
      find.byKey(const ValueKey('search-address-find')),
    );
    expect(reads, 0);
    expect(button().onPressed, isNull);
    await t.tap(find.byKey(const ValueKey('address-paste')));
    await t.pumpAndSettle();
    expect(field.text, address);
    expect(button().onPressed, isNotNull);
    await t.tap(find.byKey(const ValueKey('address-clear')));
    await t.pumpAndSettle();
    expect(field.text, isEmpty);
    expect(reads, 1);
    expect(button().onPressed, isNull);
  });
}
