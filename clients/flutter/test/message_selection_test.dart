import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:twopchat_preview/chat/conversation_preferences.dart';
import 'package:twopchat_preview/groups/group_models.dart';
import 'package:twopchat_preview/groups/group_page.dart';
import 'package:twopchat_preview/groups/groups.dart';
import 'package:twopchat_preview/l10n/app_localizations.dart';
import 'package:twopchat_preview/media/voice.dart';
import 'package:twopchat_preview/messenger/message_selection.dart';
import 'package:twopchat_preview/messenger/messenger_hub.dart';
import 'package:twopchat_preview/wallpaper/chat_wallpapers.dart';

Json _post(String id, {bool canDelete = true, String kind = 'message'}) => {
  'id': id,
  'from': 'me',
  'name': 'Me',
  'kind': kind,
  'text': 'text $id',
  'time': 1000,
  'mine': true,
  'state': 'sent',
  'canDelete': canDelete,
};

void main() {
  Finder key(String name) => find.byKey(ValueKey(name));

  Future<(_Groups, BackGuard)> open(
    WidgetTester tester,
    List<Json> posts,
  ) async {
    final groups = _Groups(posts);
    final back = BackGuard();
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('en'),
        localizationsDelegates: const [
          AppLocalizations.delegate,
          ...GlobalMaterialLocalizations.delegates,
        ],
        supportedLocales: AppLocalizations.supportedLocales,
        home: GroupPage(
          hub: _Hub(groups),
          group: 'group',
          preferences: ConversationPreferences(null),
          back: back,
          onGone: () {},
          onOpenPeer: (_, [_]) {},
          onOpenGroup: (_) {},
        ),
      ),
    );
    await tester.pumpAndSettle();
    return (groups, back);
  }

  Future<void> select(WidgetTester tester, String text) async {
    await tester.longPress(find.text(text));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Select'));
    await tester.pumpAndSettle();
  }

  testWidgets('several messages are deleted, the oldest first', (tester) async {
    final (groups, back) = await open(tester, [
      _post('1'),
      _post('2'),
      _post('3'),
    ]);
    await select(tester, 'text 3');
    expect(find.text('Selected: 1'), findsOneWidget);
    await tester.tap(key('select-1'));
    await tester.pump();
    expect(find.text('Selected: 2'), findsOneWidget);
    await tester.tap(key('selection-delete'));
    await tester.pumpAndSettle();
    expect(key('selection-delete-here'), findsNothing);
    await tester.tap(key('selection-delete-all'));
    await tester.pumpAndSettle();
    expect(groups.deleted, ['1', '3']);
    expect(key('selection-close'), findsNothing);
    expect(back.take(), isFalse);
  });

  testWidgets('only what fits all of them is offered', (tester) async {
    final (_, back) = await open(tester, [
      _post('1'),
      _post('2', canDelete: false),
    ]);
    await select(tester, 'text 1');
    expect(key('selection-delete'), findsOneWidget);
    await tester.tap(key('select-2'));
    await tester.pump();
    expect(key('selection-delete'), findsNothing);
    expect(key('selection-copy'), findsOneWidget);
    expect(key('selection-forward'), findsOneWidget);
    // Back ends the selection, and only then leaves the chat.
    expect(back.take(), isTrue);
    await tester.pump();
    expect(key('selection-close'), findsNothing);
    expect(back.take(), isFalse);
  });
}

class _Groups extends Fake with ChangeNotifier implements Groups {
  _Groups(this.json);

  final List<Json> json;
  final deleted = <String>[];

  @override
  Stream<String> get changed => const Stream.empty();

  @override
  GroupRow? row(String id) => null;

  @override
  List<String> typing(String group) => const [];

  @override
  String nameOf(String fingerprint, String inGroup) => inGroup;

  @override
  Future<GroupDetails> details(String group) async => GroupDetails(const {
    'id': 'group',
    'title': 'Group',
    'members': 2,
    'state': 'active',
    'role': 'OWNER',
    'canPost': true,
    'people': [
      {'fingerprint': 'me', 'name': 'Me', 'role': 'OWNER', 'me': true},
    ],
  });

  @override
  Future<({List<GroupPost> posts, bool more})> posts(
    String group, {
    String before = '',
    int limit = 40,
  }) async => (posts: [for (final post in json) GroupPost(post)], more: false);

  @override
  Future<String> run(
    String group,
    String action, [
    Json args = const {},
  ]) async {
    if (action == 'delete') deleted.add(args['event'] as String);
    return '';
  }

  @override
  Future<Uint8List?> picture(
    String group,
    String mark, {
    bool wallpaper = false,
  }) async => null;

  @override
  Future<void> read(String group, String event) async {}
}

class _Voice extends Fake with ChangeNotifier implements VoicePlayback {
  @override
  Future<void> stop() async {}
}

class _Wallpapers extends Fake with ChangeNotifier implements ChatWallpapers {
  @override
  Future<void> loadOne(String peer) async {}

  @override
  ChatWallpaper of(String peer) => const ChatWallpaper();
}

class _Hub extends Fake with ChangeNotifier implements MessengerHub {
  _Hub(this.groups);

  @override
  final Groups groups;

  @override
  final voice = _Voice();

  @override
  final wallpapers = _Wallpapers();

  @override
  bool get linkPreviews => false;

  @override
  HubThread? thread(String fingerprint) => null;
}
