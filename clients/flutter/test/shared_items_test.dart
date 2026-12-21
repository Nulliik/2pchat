import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:twopchat_preview/groups/group_models.dart';
import 'package:twopchat_preview/groups/group_shared.dart';
import 'package:twopchat_preview/groups/groups.dart';
import 'package:twopchat_preview/l10n/app_localizations.dart';
import 'package:twopchat_preview/media/file_previews.dart';
import 'package:twopchat_preview/messenger/messenger_hub.dart';
import 'package:twopchat_preview/messenger/shared_items.dart';
import 'package:twopchat_preview/peer/peer_message_store.dart';

class _Previews extends Fake implements FilePreviews {
  @override
  Future<Uint8List?> of(
    String peer,
    String meta, {
    required bool outgoing,
  }) async => null;

  @override
  Future<Uint8List?> oneTime(
    String peer,
    String meta, {
    required bool outgoing,
  }) async => null;
}

class _Hub extends Fake implements MessengerHub {
  _Hub(this.messages);

  final List<PeerMessage> messages;

  @override
  final FilePreviews previews = _Previews();

  @override
  Future<PeerPage> page(String peer, {int? before}) async =>
      (messages: messages, hasMore: false);
}

class _Groups extends Fake implements Groups {
  _Groups(this.items);

  final List<GroupPost> items;

  @override
  Future<({List<GroupPost> posts, bool more})> posts(
    String group, {
    String before = '',
    int limit = 40,
  }) async => (posts: items, more: false);

  @override
  Future<Uint8List?> file(
    String group,
    String event,
    int index, {
    bool sticker = false,
  }) async => null;

  @override
  String nameOf(String fingerprint, String inGroup) => inGroup;
}

PeerFile _file(
  String name, {
  bool oneTime = false,
  FileState state = FileState.ready,
}) => (
  meta: 'meta-$name',
  name: name,
  label: '',
  size: 128,
  oneTime: oneTime,
  album: null,
  state: state,
);

PeerMessage _message({
  required int sequence,
  String? text,
  bool outgoing = false,
  bool oneTime = false,
  PeerFile? file,
}) => (
  sequence: sequence,
  id: 'm$sequence',
  text: text ?? file?.name ?? '',
  outgoing: outgoing,
  delivered: true,
  read: false,
  edited: false,
  reply: null,
  reactions: const [],
  file: file,
  notice: false,
  oneTime: oneTime,
  time: DateTime(2026, 1, sequence),
);

Widget _app(Widget home) => MaterialApp(
  locale: const Locale('en'),
  supportedLocales: AppLocalizations.supportedLocales,
  localizationsDelegates: const [
    AppLocalizations.delegate,
    ...GlobalMaterialLocalizations.delegates,
  ],
  home: home,
);

Future<ValueNotifier<Object?>> _openPage(
  WidgetTester tester,
  Widget page,
) async {
  final result = ValueNotifier<Object?>(null);
  await tester.pumpWidget(
    _app(
      Scaffold(
        body: Builder(
          builder: (context) => TextButton(
            onPressed: () async {
              result.value = await Navigator.of(context).push<Object?>(
                MaterialPageRoute(builder: (_) => Scaffold(body: page)),
              );
            },
            child: const Text('open'),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('open'));
  await tester.pumpAndSettle();
  return result;
}

void main() {
  testWidgets('viewed and gone one-time media leave no entries', (
    tester,
  ) async {
    final hub = _Hub([
      _message(sequence: 1, file: _file('ready.jpg', oneTime: true)),
      _message(
        sequence: 2,
        file: _file('viewed.jpg', oneTime: true, state: FileState.viewed),
      ),
      _message(
        sequence: 3,
        outgoing: true,
        file: _file('waiting.mp4', oneTime: true, state: FileState.waiting),
      ),
      _message(
        sequence: 4,
        outgoing: true,
        file: _file('gone.mp4', oneTime: true, state: FileState.viewed),
      ),
      _message(
        sequence: 5,
        file: _file('removed.jpg', oneTime: true, state: FileState.removed),
      ),
      _message(
        sequence: 6,
        file: _file('ended.jpg', oneTime: true, state: FileState.ended),
      ),
      _message(sequence: 7, oneTime: true),
      _message(sequence: 8, file: _file('regular.jpg')),
    ]);

    await tester.pumpWidget(
      _app(
        Scaffold(
          body: SharedItems(hub: hub, peer: 'peer', kind: SharedKind.media),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey(1)), findsOneWidget);
    expect(find.byKey(const ValueKey(2)), findsNothing);
    expect(find.byKey(const ValueKey(3)), findsOneWidget);
    expect(find.byKey(const ValueKey(4)), findsNothing);
    expect(find.byKey(const ValueKey(5)), findsNothing);
    expect(find.byKey(const ValueKey(6)), findsNothing);
    expect(find.byKey(const ValueKey(7)), findsNothing);
    expect(find.byKey(const ValueKey(8)), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('long press on media jumps straight to its message', (
    tester,
  ) async {
    final message = _message(sequence: 1, file: _file('photo.jpg'));
    final hub = _Hub([message]);
    final result = await _openPage(
      tester,
      SharedItems(hub: hub, peer: 'peer', kind: SharedKind.media),
    );

    await tester.longPress(find.byKey(const ValueKey(1)));
    await tester.pumpAndSettle();

    expect(identical(result.value, message), isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets('long press on shared files, links and voice jumps to message', (
    tester,
  ) async {
    final file = _message(sequence: 1, file: _file('report.pdf'));
    final link = _message(sequence: 2, text: 'https://a.example/x');
    final voice = _message(sequence: 3, file: _file('voice_1.m4a'));
    final hub = _Hub([file, link, voice]);

    for (final (kind, finder, message) in [
      (SharedKind.files, find.text('report.pdf'), file),
      (SharedKind.links, find.text('https://a.example/x'), link),
      (SharedKind.voice, find.text('voice_1.m4a'), voice),
    ]) {
      final result = await _openPage(
        tester,
        SharedItems(hub: hub, peer: 'peer', kind: kind),
      );
      await tester.longPress(finder);
      await tester.pumpAndSettle();
      expect(identical(result.value, message), isTrue);
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets('long press on group shared media jumps to its post', (
    tester,
  ) async {
    final post = GroupPost({
      'id': 'g1',
      'from': 'member',
      'name': 'Member',
      'kind': 'message',
      'time': 0,
      'files': [
        {'name': 'clip.mp4', 'size': 128, 'have': 128},
      ],
    });
    final groups = _Groups([post]);
    final result = await _openPage(
      tester,
      GroupSharedList(groups: groups, group: 'group', kind: SharedKind.media),
    );

    await tester.longPress(find.byKey(const ValueKey('group-media-g1-0')));
    await tester.pumpAndSettle();

    expect(result.value, 'g1');
    expect(tester.takeException(), isNull);
  });

  testWidgets('group media selection can stay on the profile route', (
    tester,
  ) async {
    final post = GroupPost({
      'id': 'g1',
      'from': 'member',
      'name': 'Member',
      'kind': 'message',
      'time': 0,
      'files': [
        {'name': 'photo.jpg', 'size': 128, 'have': 128},
      ],
    });
    final selected = <String>[];
    await tester.pumpWidget(
      _app(
        Scaffold(
          body: GroupSharedList(
            groups: _Groups([post]),
            group: 'group',
            kind: SharedKind.media,
            onSelect: selected.add,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final tile = find.byKey(const ValueKey('group-media-g1-0'));
    expect(tile, findsOneWidget);
    await tester.longPress(tile);
    await tester.pumpAndSettle();

    expect(selected, ['g1']);
    expect(find.byType(Scaffold), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('group shared tabs coordinate with the profile on desktop', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    await tester.binding.setSurfaceSize(const Size(400, 640));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final post = GroupPost({
      'id': 'g1',
      'from': 'member',
      'name': 'Member',
      'kind': 'message',
      'time': 0,
      'text': List.generate(
        30,
        (index) => 'https://example.com/scroll-$index',
      ).join(' '),
    });
    await tester.pumpWidget(
      _app(
        DefaultTabController(
          length: 1,
          child: Scaffold(
            body: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 760),
                child: NestedScrollView(
                  headerSliverBuilder: (context, _) => [
                    SliverToBoxAdapter(
                      child: SizedBox(
                        key: const ValueKey('profile-header'),
                        height: 360,
                      ),
                    ),
                    const SliverToBoxAdapter(
                      child: TabBar(tabs: [Tab(text: 'Links')]),
                    ),
                  ],
                  body: TabBarView(
                    children: [
                      GroupSharedList(
                        key: const ValueKey('group-shared-links'),
                        groups: _Groups([post]),
                        group: 'group',
                        kind: SharedKind.links,
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final header = find.byKey(const ValueKey('profile-header'));
    final start = tester.getTopLeft(header).dy;
    final inner = find.descendant(
      of: find.byKey(const ValueKey('group-shared-links')),
      matching: find.byType(Scrollable),
    );
    await tester.drag(inner.first, const Offset(0, -300));
    await tester.pumpAndSettle();

    expect(tester.getTopLeft(header).dy, lessThan(start));
    expect(tester.takeException(), isNull);
  });

  testWidgets('an empty group shared tab coordinates with the profile', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    await tester.binding.setSurfaceSize(const Size(400, 640));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      _app(
        DefaultTabController(
          length: 1,
          child: Scaffold(
            body: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 760),
                child: NestedScrollView(
                  headerSliverBuilder: (context, _) => [
                    SliverToBoxAdapter(
                      child: SizedBox(
                        key: const ValueKey('profile-header'),
                        height: 360,
                      ),
                    ),
                    const SliverToBoxAdapter(
                      child: TabBar(tabs: [Tab(text: 'Links')]),
                    ),
                  ],
                  body: TabBarView(
                    children: [
                      GroupSharedList(
                        key: const ValueKey('group-shared-links'),
                        groups: _Groups(const []),
                        group: 'group',
                        kind: SharedKind.links,
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final header = find.byKey(const ValueKey('profile-header'));
    final start = tester.getTopLeft(header).dy;
    final emptyNote = find.byKey(const ValueKey('shared-empty'));
    await tester.drag(emptyNote, const Offset(0, -300));
    await tester.pumpAndSettle();

    expect(tester.getTopLeft(header).dy, lessThan(start));
    expect(tester.takeException(), isNull);
  });
}
