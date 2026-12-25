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
import 'package:twopchat_preview/engine/engine_service.dart';
import 'package:twopchat_preview/groups/group_models.dart';
import 'package:twopchat_preview/groups/groups.dart';
import 'package:twopchat_preview/l10n/app_localizations.dart';
import 'package:twopchat_preview/messenger/profile_dialog.dart';
import 'package:twopchat_preview/lock/app_lock.dart';
import 'package:twopchat_preview/lock/lock_screen.dart';
import 'package:twopchat_preview/theme/twopchat_theme.dart';

class _Hub extends Fake implements MessengerHub {}

class _Groups extends Fake implements Groups {
  @override
  int damaged = 0;

  @override
  bool on = true;

  @override
  List<GroupRow> rows = [];

  @override
  List<GroupInvite> invites = [];

  @override
  List<String> typing(String group) => const [];

  @override
  String nameOf(String fingerprint, String inGroup) => 'Morgan';

  @override
  Future<Uint8List?> picture(
    String group,
    String mark, {
    bool wallpaper = false,
  }) async => null;
}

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

class _Lock extends Fake implements AppLock {
  _Lock({
    this._numericCode = false,
    this._codeLength,
    this._hasEraseCode = false,
    this._eraseNumericCode,
  });

  String? submitted;
  final bool? _numericCode;
  final int? _codeLength;
  final bool _hasEraseCode;
  final bool? _eraseNumericCode;
  @override
  int? get eraseCodeLength => null;

  @override
  bool get usesNumericPad => _numericCode == true;

  @override
  bool? get numericCode => _numericCode;

  @override
  int? get codeLength => _codeLength;

  @override
  bool get hasEraseCode => _hasEraseCode;

  @override
  bool? get eraseNumericCode => _eraseNumericCode;

  @override
  Duration get wait => Duration.zero;

  @override
  Future<UnlockResult> unlock(String code) async {
    submitted = code;
    return UnlockResult.wrong;
  }
}

void main() {
  Future<void> narrow(
    WidgetTester t,
    Widget body, {
    bool reduceMotion = false,
  }) async {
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
          ).copyWith(reduceMotion: reduceMotion),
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

  testWidgets('phone inbox switches between personal and group chats', (
    t,
  ) async {
    final model = ChatViewModel(_Store());
    final prefs = ConversationPreferences(null);
    final groups = _Groups();
    groups.rows = [
      GroupRow({
        'id': 'group-1',
        'title': 'Team',
        'state': 'active',
        'time': 1760000000000,
      }),
    ];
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
        groups: groups,
        onOpenGroup: (_) {},
      ),
    );

    expect(
      find.byKey(const ValueKey('conversation-kind-tabs')),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('chat-1')), findsOneWidget);
    expect(find.byKey(const ValueKey('group-group-1')), findsNothing);
    await t.drag(
      find.byKey(const ValueKey('conversation-tab-swipe-area')),
      const Offset(-180, 0),
    );
    await t.pump(const Duration(milliseconds: 80));
    final swipeTransition = find.byKey(
      const ValueKey('conversation-tab-slide-transition'),
    );
    expect(swipeTransition, findsOneWidget);
    expect(
      t.widget<SlideTransition>(swipeTransition).position.value.dx,
      greaterThan(0),
    );
    await t.pumpAndSettle();
    expect(find.byKey(const ValueKey('chat-1')), findsNothing);
    final mobileAvatar = t.widget<ProfileAvatar>(
      find.descendant(
        of: find.byKey(const ValueKey('group-group-1')),
        matching: find.byType(ProfileAvatar),
      ),
    );
    expect(mobileAvatar.radius, 20);
    final mobileGroupTile = t.widget<ListTile>(
      find.descendant(
        of: find.byKey(const ValueKey('group-group-1')),
        matching: find.byType(ListTile),
      ),
    );
    expect(
      (mobileGroupTile.shape! as RoundedRectangleBorder).side.style,
      BorderStyle.none,
    );
    expect(find.byKey(const ValueKey('group-group-1')), findsOneWidget);

    await t.drag(
      find.byKey(const ValueKey('conversation-tab-swipe-area')),
      const Offset(0, -120),
    );
    await t.pumpAndSettle();
    expect(find.byKey(const ValueKey('chat-1')), findsNothing);
    expect(find.byKey(const ValueKey('group-group-1')), findsOneWidget);

    await t.drag(
      find.byKey(const ValueKey('conversation-tab-swipe-area')),
      const Offset(180, 0),
    );
    await t.pumpAndSettle();
    expect(find.byKey(const ValueKey('chat-1')), findsOneWidget);
    expect(find.byKey(const ValueKey('group-group-1')), findsNothing);

    await t.tap(find.byKey(const ValueKey('groups-kind-tab-label')));
    await t.pumpAndSettle();
    expect(find.byKey(const ValueKey('chat-1')), findsNothing);
    expect(find.byKey(const ValueKey('group-group-1')), findsOneWidget);
    expect(t.takeException(), isNull);

    await narrow(
      t,
      ConversationList(
        model: model,
        preferences: prefs,
        wide: true,
        onOpen: (_) {},
        onCreate: null,
        onFind: () {},
        onOpenPeer: (_) {},
        network: const [],
        groups: groups,
        onOpenGroup: (_) {},
      ),
    );
    expect(find.byKey(const ValueKey('conversation-kind-tabs')), findsNothing);
    expect(find.byKey(const ValueKey('personal-chat-section')), findsOneWidget);
    expect(find.byKey(const ValueKey('group-chat-section')), findsOneWidget);
    expect(find.byKey(const ValueKey('chat-1')), findsOneWidget);
    final wideAvatar = t.widget<ProfileAvatar>(
      find.descendant(
        of: find.byKey(const ValueKey('group-group-1')),
        matching: find.byType(ProfileAvatar),
      ),
    );
    expect(wideAvatar.radius, 20);
    final wideGroupTile = t.widget<ListTile>(
      find.descendant(
        of: find.byKey(const ValueKey('group-group-1')),
        matching: find.byType(ListTile),
      ),
    );
    expect(
      (wideGroupTile.shape! as RoundedRectangleBorder).side.style,
      BorderStyle.none,
    );
    expect(find.byKey(const ValueKey('group-group-1')), findsOneWidget);
    expect(t.takeException(), isNull);
  });

  testWidgets('unread filter works across tabs and with search', (t) async {
    final model = ChatViewModel(_Store());
    final prefs = ConversationPreferences(null);
    final groups = _Groups()
      ..rows = [
        GroupRow({
          'id': 'unread-group',
          'title': 'Команда',
          'state': 'active',
          'unread': 3,
        }),
        GroupRow({
          'id': 'read-group',
          'title': 'Архив',
          'state': 'active',
          'unread': 0,
        }),
      ];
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
        network: const [
          HubThread(
            peer: 'AQ==',
            title: 'Анна',
            presence: PeerPresence.offline,
            typing: false,
            saved: true,
            unread: 2,
          ),
          HubThread(
            peer: 'Ag==',
            title: 'Борис',
            presence: PeerPresence.offline,
            typing: false,
            saved: true,
          ),
        ],
        groups: groups,
        onOpenGroup: (_) {},
      ),
    );

    await t.tap(find.byKey(const ValueKey('conversation-unread-filter')));
    await t.pumpAndSettle();
    expect(
      t
          .widget<IconButton>(
            find.byKey(const ValueKey('conversation-unread-filter')),
          )
          .isSelected,
      isTrue,
    );
    expect(find.byKey(const ValueKey('peer-AQ==')), findsOneWidget);
    expect(find.byKey(const ValueKey('peer-Ag==')), findsNothing);
    expect(find.byKey(const ValueKey('chat-1')), findsNothing);

    await t.tap(find.byKey(const ValueKey('groups-kind-tab-label')));
    await t.pumpAndSettle();
    expect(find.byKey(const ValueKey('group-unread-group')), findsOneWidget);
    expect(find.byKey(const ValueKey('group-read-group')), findsNothing);

    await t.tap(find.byIcon(Icons.search_rounded));
    await t.pumpAndSettle();
    await t.enterText(
      find.byKey(const ValueKey('conversation-search')),
      'архив',
    );
    await t.pumpAndSettle();
    expect(find.byKey(const ValueKey('group-unread-group')), findsNothing);
    expect(find.text('Ничего не найдено'), findsOneWidget);
    expect(t.takeException(), isNull);
  });

  testWidgets('unread filter can be cleared from its empty state', (t) async {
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
      ),
    );

    await t.tap(find.byKey(const ValueKey('conversation-unread-filter')));
    await t.pumpAndSettle();
    expect(find.text('Нет непрочитанных чатов'), findsOneWidget);
    await t.tap(find.text('Показать все чаты'));
    await t.pumpAndSettle();
    expect(find.byKey(const ValueKey('chat-1')), findsOneWidget);
    expect(t.takeException(), isNull);
  });

  testWidgets('lock screen explains the code and keeps reveal temporary', (
    t,
  ) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(360, 740);
    addTearDown(t.view.resetPhysicalSize);
    addTearDown(t.view.resetDevicePixelRatio);
    final lock = _Lock();
    await t.pumpWidget(
      MaterialApp(
        locale: const Locale('ru'),
        localizationsDelegates: const [
          AppLocalizations.delegate,
          ...GlobalMaterialLocalizations.delegates,
        ],
        supportedLocales: AppLocalizations.supportedLocales,
        theme: twopchatTheme(Brightness.light),
        home: LockScreen(lock: lock),
      ),
    );
    await t.pump();

    expect(find.text('Введите код, чтобы вернуться к чатам.'), findsOneWidget);
    final field = find.descendant(
      of: find.byKey(const ValueKey('lock-code')),
      matching: find.byType(TextField),
    );
    expect(
      t.widget<TextField>(field).keyboardType,
      TextInputType.visiblePassword,
    );
    expect(t.widget<TextField>(field).obscureText, isTrue);
    await t.enterText(field, 'private-code');
    await t.tap(find.byKey(const ValueKey('lock-code-visibility')));
    await t.pump();
    expect(t.widget<TextField>(field).obscureText, isFalse);
    expect(t.widget<TextField>(field).controller!.text, 'private-code');
    await t.tap(find.byKey(const ValueKey('lock-open')));
    await t.pumpAndSettle();
    expect(lock.submitted, 'private-code');
    expect(find.text('Неверный код'), findsOneWidget);
    expect(t.widget<TextField>(field).obscureText, isTrue);
    expect(t.widget<TextField>(field).controller!.text, isEmpty);
    expect(t.takeException(), isNull);
  });

  testWidgets('lock screen remains usable in a short dark viewport', (t) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(320, 360);
    addTearDown(t.view.resetPhysicalSize);
    addTearDown(t.view.resetDevicePixelRatio);
    final lock = _Lock(numericCode: true, codeLength: 4);
    await t.pumpWidget(
      MaterialApp(
        locale: const Locale('ru'),
        localizationsDelegates: const [
          AppLocalizations.delegate,
          ...GlobalMaterialLocalizations.delegates,
        ],
        supportedLocales: AppLocalizations.supportedLocales,
        theme: twopchatTheme(Brightness.dark),
        home: LockScreen(lock: lock),
      ),
    );
    await t.pump();

    expect(find.text('Введите код, чтобы вернуться к чатам.'), findsNothing);
    expect(find.byKey(const ValueKey('lock-code')), findsNothing);
    expect(find.byKey(const ValueKey('lock-digit-7')), findsOneWidget);
    expect(find.byKey(const ValueKey('lock-open')), findsOneWidget);
    final indicatorCenter = t
        .getCenter(find.byKey(const ValueKey('lock-pin-indicators')))
        .dx;
    final firstDot = t
        .getCenter(find.byKey(const ValueKey('lock-pin-dot-0')))
        .dx;
    final fourthDot = t
        .getCenter(find.byKey(const ValueKey('lock-pin-dot-3')))
        .dx;
    expect(((firstDot + fourthDot) / 2 - indicatorCenter).abs(), lessThan(0.5));
    for (final pair in const [
      ('1', 'lock-delete-digit'),
      ('2', 'lock-digit-0'),
      ('3', 'lock-open'),
    ]) {
      expect(
        (t.getCenter(find.byKey(ValueKey('lock-digit-${pair.$1}'))).dx -
                t.getCenter(find.byKey(ValueKey(pair.$2))).dx)
            .abs(),
        lessThan(0.5),
      );
    }
    expect(t.takeException(), isNull);
  });

  testWidgets('numeric PIN uses its own keypad and submits entered digits', (
    t,
  ) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(360, 740);
    addTearDown(t.view.resetPhysicalSize);
    addTearDown(t.view.resetDevicePixelRatio);
    final lock = _Lock(numericCode: true, codeLength: 4);
    await t.pumpWidget(
      MaterialApp(
        locale: const Locale('en'),
        localizationsDelegates: const [
          AppLocalizations.delegate,
          ...GlobalMaterialLocalizations.delegates,
        ],
        supportedLocales: AppLocalizations.supportedLocales,
        theme: twopchatTheme(Brightness.light),
        home: LockScreen(lock: lock),
      ),
    );
    await t.pump();

    expect(find.byKey(const ValueKey('lock-code')), findsNothing);
    for (final digit in List.generate(10, (index) => '$index')) {
      expect(find.byKey(ValueKey('lock-digit-$digit')), findsOneWidget);
    }
    final indicatorCenter = t
        .getCenter(find.byKey(const ValueKey('lock-pin-indicators')))
        .dx;
    final dotCenter =
        (t.getCenter(find.byKey(const ValueKey('lock-pin-dot-0'))).dx +
            t.getCenter(find.byKey(const ValueKey('lock-pin-dot-3'))).dx) /
        2;
    expect((dotCenter - indicatorCenter).abs(), lessThan(0.5));
    final leftKey = t.getCenter(find.byKey(const ValueKey('lock-digit-1'))).dx;
    final middleKey = t
        .getCenter(find.byKey(const ValueKey('lock-digit-2')))
        .dx;
    final rightKey = t.getCenter(find.byKey(const ValueKey('lock-digit-3'))).dx;
    expect((middleKey - (leftKey + rightKey) / 2).abs(), lessThan(0.5));
    expect(
      t
          .widget<Semantics>(find.byKey(const ValueKey('lock-pin-indicators')))
          .properties
          .label,
      '0 digits entered',
    );

    Future<void> tapPinControl(Key key) async {
      final control = find.byKey(key);
      await t.ensureVisible(control);
      await t.tap(control);
      await t.pump();
    }

    for (final digit in ['1', '2', '3']) {
      await tapPinControl(ValueKey('lock-digit-$digit'));
    }
    await t.pump();
    expect(
      t
          .widget<Semantics>(find.byKey(const ValueKey('lock-pin-indicators')))
          .properties
          .label,
      '3 digits entered',
    );
    await tapPinControl(const ValueKey('lock-delete-digit'));
    await tapPinControl(const ValueKey('lock-digit-4'));
    await tapPinControl(const ValueKey('lock-digit-5'));
    expect(
      t.widget<FilledButton>(find.byKey(const ValueKey('lock-open'))).onPressed,
      isNotNull,
    );
    expect(
      t
          .widget<FilledButton>(find.byKey(const ValueKey('lock-digit-0')))
          .onPressed,
      isNull,
    );
    expect(
      t
          .widget<Semantics>(find.byKey(const ValueKey('lock-pin-indicators')))
          .properties
          .label,
      '4 digits entered',
    );

    await tapPinControl(const ValueKey('lock-open'));
    await t.pumpAndSettle();
    expect(lock.submitted, '1245');
    expect(find.text('Wrong code'), findsOneWidget);
    expect(
      t
          .widget<Semantics>(find.byKey(const ValueKey('lock-pin-indicators')))
          .properties
          .label,
      '0 digits entered',
    );
    expect(t.takeException(), isNull);
  });

  testWidgets('PIN mode offers text entry when erase code is alphanumeric', (
    t,
  ) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(360, 740);
    addTearDown(t.view.resetPhysicalSize);
    addTearDown(t.view.resetDevicePixelRatio);
    final lock = _Lock(
      numericCode: true,
      codeLength: 4,
      hasEraseCode: true,
      eraseNumericCode: false,
    );
    await t.pumpWidget(
      MaterialApp(
        locale: const Locale('ru'),
        localizationsDelegates: const [
          AppLocalizations.delegate,
          ...GlobalMaterialLocalizations.delegates,
        ],
        supportedLocales: AppLocalizations.supportedLocales,
        theme: twopchatTheme(Brightness.dark),
        home: LockScreen(lock: lock),
      ),
    );
    await t.pump();

    final switchMode = find.byKey(const ValueKey('lock-use-text-code'));
    await t.ensureVisible(switchMode);
    await t.tap(switchMode);
    await t.pumpAndSettle();
    expect(find.byKey(const ValueKey('lock-code')), findsOneWidget);
    expect(find.byKey(const ValueKey('lock-use-pin-pad')), findsOneWidget);
    expect(t.takeException(), isNull);
  });

  testWidgets('PIN mode keeps text entry for an unclassified old erase code', (
    t,
  ) async {
    final lock = _Lock(
      numericCode: true,
      codeLength: 4,
      hasEraseCode: true,
      eraseNumericCode: null,
    );
    await t.pumpWidget(
      MaterialApp(
        locale: const Locale('en'),
        localizationsDelegates: const [
          AppLocalizations.delegate,
          ...GlobalMaterialLocalizations.delegates,
        ],
        supportedLocales: AppLocalizations.supportedLocales,
        theme: twopchatTheme(Brightness.light),
        home: LockScreen(lock: lock),
      ),
    );
    await t.pump();

    expect(find.byKey(const ValueKey('lock-use-text-code')), findsOneWidget);
    expect(find.byKey(const ValueKey('lock-code')), findsNothing);
    expect(t.takeException(), isNull);
  });

  testWidgets('tab transition respects reduced motion preference', (t) async {
    final model = ChatViewModel(_Store());
    final prefs = ConversationPreferences(null);
    final groups = _Groups();
    groups.rows = [
      GroupRow({
        'id': 'group-1',
        'title': 'Team',
        'state': 'active',
        'time': 1760000000000,
      }),
    ];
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
        groups: groups,
        onOpenGroup: (_) {},
      ),
      reduceMotion: true,
    );

    await t.tap(find.byKey(const ValueKey('groups-kind-tab-label')));
    await t.pump();
    expect(
      find.byKey(const ValueKey('conversation-tab-slide-transition')),
      findsNothing,
    );
    await t.pumpAndSettle();
    expect(find.byKey(const ValueKey('group-group-1')), findsOneWidget);
    expect(t.takeException(), isNull);
  });

  testWidgets('tab transition slides content into the list', (t) async {
    final model = ChatViewModel(_Store());
    final prefs = ConversationPreferences(null);
    final groups = _Groups();
    groups.rows = [
      GroupRow({
        'id': 'group-1',
        'title': 'Team',
        'state': 'active',
        'time': 1760000000000,
      }),
    ];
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
        groups: groups,
        onOpenGroup: (_) {},
      ),
    );

    await t.tap(find.byKey(const ValueKey('groups-kind-tab-label')));
    await t.pump(const Duration(milliseconds: 80));
    final transition = find.byKey(
      const ValueKey('conversation-tab-slide-transition'),
    );
    expect(transition, findsOneWidget);
    expect(
      t.widget<SlideTransition>(transition).position.value.dx,
      greaterThan(0),
    );
    await t.pumpAndSettle();
    expect(find.byKey(const ValueKey('group-group-1')), findsOneWidget);
    expect(t.takeException(), isNull);
  });

  testWidgets(
    'group invite card shows details and runs both actions at phone width',
    (t) async {
      final model = ChatViewModel(_Store());
      final prefs = ConversationPreferences(null);
      final groups = _Groups()
        ..invites = [
          GroupInvite({
            'id': 'invite-1',
            'from': 'contact-1',
            'title': 'Weekend plans',
            'about': 'A place to coordinate the trip.',
            'members': 7,
            'created': 1760000000000,
          }),
        ];
      var accepted = 0;
      var declined = 0;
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
          groups: groups,
          onInvite: (_) => accepted++,
          onDeclineInvite: (_) async => declined++,
        ),
      );

      expect(find.text('Weekend plans'), findsNothing);
      await t.tap(find.byKey(const ValueKey('groups-kind-tab-label')));
      await t.pumpAndSettle();
      expect(find.text('Weekend plans'), findsOneWidget);
      expect(find.text('A place to coordinate the trip.'), findsOneWidget);
      expect(find.text('Пригласил: Morgan'), findsOneWidget);
      expect(find.text('7 участников'), findsOneWidget);
      expect(find.byKey(const ValueKey('invite-accept')), findsOneWidget);
      expect(find.byKey(const ValueKey('invite-decline')), findsOneWidget);
      expect(t.takeException(), isNull);

      final accept = find.byKey(const ValueKey('invite-accept'));
      await t.ensureVisible(accept);
      await t.pumpAndSettle();
      await t.tap(accept);
      await t.pumpAndSettle();
      final decline = find.byKey(const ValueKey('invite-decline'));
      await t.ensureVisible(decline);
      await t.pumpAndSettle();
      await t.tap(decline);
      await t.pumpAndSettle();

      expect(accepted, 1);
      expect(declined, 1);
      expect(t.takeException(), isNull);
    },
  );

  testWidgets('empty group tab distinguishes enabled and disabled groups', (
    t,
  ) async {
    final model = ChatViewModel(_Store());
    final prefs = ConversationPreferences(null);
    final groups = _Groups();
    addTearDown(model.dispose);
    addTearDown(prefs.dispose);
    await model.loadConversations();

    Future<void> showInbox() => narrow(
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
        groups: groups,
      ),
    );

    await showInbox();
    await t.tap(find.byKey(const ValueKey('groups-kind-tab-label')));
    await t.pumpAndSettle();
    expect(find.text('Пока нет групп'), findsOneWidget);
    expect(find.text('Группы выключены: их ключ не читается.'), findsNothing);

    groups.on = false;
    await showInbox();
    expect(find.text('Группы выключены: их ключ не читается.'), findsOneWidget);
    expect(t.takeException(), isNull);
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
