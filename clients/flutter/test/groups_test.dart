import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:twopchat_preview/groups/group_dialogs.dart';
import 'package:twopchat_preview/chat/message_bubble.dart';
import 'package:twopchat_preview/groups/group_mentions.dart';
import 'package:twopchat_preview/groups/group_models.dart';
import 'package:twopchat_preview/groups/group_poll.dart';
import 'package:twopchat_preview/groups/group_shared.dart';
import 'package:twopchat_preview/groups/group_text.dart';
import 'package:twopchat_preview/l10n/app_localizations.dart';
import 'package:twopchat_preview/messenger/shared_items.dart';

Widget _app(
  Widget child, {
  Locale locale = const Locale('en'),
  double text = 1,
}) => MaterialApp(
  locale: locale,
  supportedLocales: AppLocalizations.supportedLocales,
  localizationsDelegates: const [
    AppLocalizations.delegate,
    ...GlobalMaterialLocalizations.delegates,
  ],
  home: Builder(
    builder: (context) => MediaQuery(
      data: MediaQuery.of(context)
          .copyWith(textScaler: TextScaler.linear(text)),
      child: Scaffold(body: SingleChildScrollView(child: child)),
    ),
  ),
);

GroupPost _post(Map<String, Object?> more) => GroupPost({
  'id': 'e',
  'from': 'f',
  'name': 'N',
  'kind': 'message',
  'time': 0,
  ...more,
});

void main() {
  testWidgets('Tor can be chosen only where it is allowed', (tester) async {
    final chosen = <bool>[];
    await tester.pumpWidget(
      _app(GroupConnections(tor: true, allowed: true, onChanged: chosen.add)),
    );
    expect(
      tester.widget<RadioGroup<bool>>(find.byType(RadioGroup<bool>)).groupValue,
      isTrue,
    );
    await tester.tap(find.byKey(const ValueKey('group-contacts')));
    expect(chosen, [false]);

    chosen.clear();
    await tester.pumpWidget(
      _app(GroupConnections(tor: true, allowed: false, onChanged: chosen.add)),
    );
    expect(
      tester.widget<RadioGroup<bool>>(find.byType(RadioGroup<bool>)).groupValue,
      isFalse,
    );
    expect(find.textContaining('turned off'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('group-tor')));
    expect(chosen, isEmpty);
  });

  for (final locale in AppLocalizations.supportedLocales) {
    testWidgets('the choice and a poll fit a narrow window in $locale', (
      tester,
    ) async {
      await tester.binding.setSurfaceSize(const Size(320, 640));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(
        _app(
          Column(
            children: [
              GroupConnections(tor: true, allowed: true, onChanged: (_) {}),
              GroupConnections(tor: true, allowed: false, onChanged: (_) {}),
              GroupPollView(
                post: _post({
                  'kind': 'poll',
                  'text': 'A question that is rather long for this window?',
                  'options': [
                    {
                      'votes': 2,
                      'text': 'An answer that is long too',
                      'by': ['a', 'b'],
                    },
                    {'text': 'No', 'by': <String>[], 'mine': true},
                  ],
                }),
                onVote: (_) {},
              ),
            ],
          ),
          locale: locale,
          text: 2,
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('a poll needs a question and two different answers', (
    tester,
  ) async {
    GroupPollDraft? made;
    await tester.pumpWidget(
      _app(
        Builder(
          builder: (context) => TextButton(
            onPressed: () async => made = await askForPoll(context),
            child: const Text('open'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    Finder key(String name) => find.byKey(ValueKey(name));
    bool ready() =>
        tester.widget<FilledButton>(key('poll-create')).onPressed != null;
    expect(ready(), isFalse);
    await tester.enterText(key('poll-question'), ' Which? ');
    await tester.enterText(key('poll-option-0'), 'One');
    await tester.enterText(key('poll-option-1'), 'One ');
    await tester.pump();
    expect(ready(), isFalse);
    await tester.enterText(key('poll-option-1'), 'Two');
    await tester.pumpAndSettle();
    expect(key('poll-option-2'), findsOneWidget);
    expect(ready(), isTrue);
    await tester.tap(key('poll-create'));
    await tester.pumpAndSettle();
    expect(made!.question, 'Which?');
    expect(made!.options, ['One', 'Two']);
  });

  testWidgets('a vote in a poll cannot be changed', (tester) async {
    final votes = <int>[];
    await tester.pumpWidget(
      _app(
        GroupPollView(
          post: _post({
            'kind': 'poll',
            'text': 'Which?',
            'options': [
              {'text': 'a', 'by': <String>[], 'votes': 1, 'mine': true},
              {'text': 'b', 'by': <String>[], 'votes': 0},
            ],
          }),
          onVote: votes.add,
        ),
      ),
    );
    await tester.tap(find.byKey(const ValueKey('vote-0')));
    await tester.tap(find.byKey(const ValueKey('vote-1')));
    expect(votes, isEmpty);
  });

  testWidgets('a poll without a vote can be answered once', (tester) async {
    final votes = <int>[];
    await tester.pumpWidget(
      _app(
        GroupPollView(
          post: _post({
            'kind': 'poll',
            'text': 'Which?',
            'options': [
              {'text': 'a', 'by': <String>[], 'votes': 0},
              {'text': 'b', 'by': <String>[], 'votes': 0},
            ],
          }),
          onVote: votes.add,
        ),
      ),
    );
    await tester.tap(find.byKey(const ValueKey('vote-1')));
    expect(votes, [1]);
  });

  testWidgets('an anonymous poll shows only the numbers', (tester) async {
    GroupPollDraft? made;
    await tester.pumpWidget(
      _app(
        Column(
          children: [
            GroupPollView(
              post: _post({
                'kind': 'poll',
                'text': '?',
                'anonymous': true,
                'options': [
                  {'text': 'a', 'by': <String>[], 'votes': 3},
                  {'text': 'b', 'by': <String>[], 'votes': 0},
                ],
              }),
              onVote: null,
            ),
            Builder(
              builder: (context) => TextButton(
                onPressed: () async => made = await askForPoll(context),
                child: const Text('open'),
              ),
            ),
          ],
        ),
      ),
    );
    expect(find.text('3 votes · Anonymous poll'), findsOneWidget);
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    Finder key(String name) => find.byKey(ValueKey(name));
    await tester.enterText(key('poll-question'), 'Which?');
    await tester.enterText(key('poll-option-0'), 'One');
    await tester.enterText(key('poll-option-1'), 'Two');
    await tester.pump();
    await tester.ensureVisible(key('poll-anonymous'));
    await tester.tap(key('poll-anonymous'));
    await tester.pump();
    expect(find.textContaining('still signed'), findsOneWidget);
    await tester.tap(key('poll-create'));
    await tester.pumpAndSettle();
    expect(made?.anonymous, isTrue);
  });

  test('what the engine says is read, also when something is missing', () {
    final row = GroupRow({'id': 'g'});
    expect((row.state, row.last, row.unread), (GroupState.broken, null, 0));
    final post = _post({
      'files': [
        {'name': 'a', 'size': 5, 'have': 5},
      ],
      'state': 'waiting',
    });
    expect(post.files.single.complete, isTrue);
    expect(post.waiting, isTrue);
    final details = GroupDetails({
      'id': 'g',
      'state': 'active',
      'role': 'OWNER',
      'people': [
        {'fingerprint': 'f', 'role': 'ADMINISTRATOR', 'status': 'RESTRICTED'},
      ],
    });
    expect(details.isOwner, isTrue);
    expect(details.people.single.role, GroupRole.administrator);
    expect(details.people.single.restricted, isTrue);
    expect(details.people.single.mayManage, isFalse);
  });

  test('a mention is a word, as the engine sees it', () {
    final mentions = GroupMentions(['Anna', 'Анна Б', 'a.b', '']);
    String marked(String text) =>
        [for (final m in mentions.of(text)) m.textInside(text)].join('|');
    expect(marked('hi @anna, look (@ANNA)'), '@anna|@ANNA');
    expect(marked('@annabel x@anna @anna_2 anna @'), '');
    expect(marked('да, @анна б.'), '@анна б');
    expect(marked('@анна бо @a-b'), '');
    expect(marked('@a.b'), '@a.b');
    expect(GroupMentions(const []).of('@'), isEmpty);
    // The longer name, where both fit.
    final text = GroupMentions(['An', 'An Li']).of('@an li');
    expect(text.single.end, 6);
    final span = markedText('hi @anna!', mentions.of('hi @anna!'));
    expect(span.toPlainText(), 'hi @anna!');
    expect(span.children, hasLength(3));
  });

  test('what is typed after @ is completed', () {
    TextEditingValue at(String text, [int? caret]) => TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(offset: caret ?? text.length),
    );
    expect(mentionQuery(at('hi @an'))?.query, 'an');
    expect(mentionQuery(at('@'))?.query, '');
    expect(mentionQuery(at('(@Анна Б'))?.query, 'Анна Б');
    expect(mentionQuery(at('mail@an')), isNull);
    expect(mentionQuery(at('я@an')), isNull);
    expect(mentionQuery(at('@an\nx')), isNull);
    expect(mentionQuery(at('hi @an', 2)), isNull);
    expect(mentionQuery(at('@${'a' * 60}')), isNull);
    expect(mentionQuery(const TextEditingValue(text: '@an')), isNull);
    final done = withMention(at('hi @an there', 6), 'Anna B');
    expect(done.text, 'hi @Anna B there');
    expect(done.selection.baseOffset, 11);
  });

  test('only what is here can be forwarded', () {
    expect(_post({'text': 'a'}).mayForward, isTrue);
    expect(_post({}).mayForward, isFalse);
    expect(_post({'text': 'a', 'deleted': true}).mayForward, isFalse);
    expect(_post({'text': 'a', 'kind': 'poll'}).mayForward, isFalse);
    expect(_post({'text': 'a', 'state': 'waiting'}).mayForward, isFalse);
    Map<String, Object?> file(int have) => {
      'name': 'a',
      'size': 5,
      'have': have,
    };
    expect(
      _post({
        'files': [file(5), file(5)],
      }).mayForward,
      isTrue,
    );
    expect(
      _post({
        'files': [file(5), file(4)],
        'text': 'a',
      }).mayForward,
      isFalse,
    );
  });

  test('shared media, files and links are told apart', () {
    final post = _post({
      'text': 'see https://a.example/x, https://u@b.example and http://c.d.',
      'files': [
        for (final name in [
          'a.jpg',
          'b.zip',
          'c.mp4',
          'song.mp3',
          'voice_1.m4a',
          '2psticker_x.webp',
        ])
          {'name': name, 'size': 5},
      ],
    });
    List<(int, String)> items(SharedKind kind) => [
      for (final item in groupSharedItems(post, kind)) (item.index, item.label),
    ];
    expect(items(SharedKind.media), [(0, 'a.jpg'), (2, 'c.mp4')]);
    expect(items(SharedKind.files), [(1, 'b.zip'), (3, 'song.mp3')]);
    expect(items(SharedKind.voice), [(4, 'voice_1.m4a')]);
    for (final kind in [SharedKind.media, SharedKind.files, SharedKind.voice]) {
      expect(
        sharedKindIncludesFile(kind, 'song.mp3', 5),
        kind == SharedKind.files,
      );
      expect(
        sharedKindIncludesFile(kind, 'voice_1.m4a', 5),
        kind == SharedKind.voice,
      );
    }
    expect(items(SharedKind.links), [
      (-1, 'https://a.example/x'),
      (-1, 'http://c.d'),
    ]);
    expect(
      groupSharedItems(
        _post({'text': 'http://c.d', 'deleted': true}),
        SharedKind.links,
      ),
      isEmpty,
    );
  });

  test('previews name what is not text', () {
    final strings = lookupAppLocalizations(const Locale('en'));
    String preview(Map<String, Object?> more) {
      final post = _post(more);
      return groupPreview(
        strings,
        kind: post.kind,
        text: post.text,
        files: post.files,
      );
    }

    expect(preview({'kind': 'poll', 'text': 'Which?'}), '📊 Which?');
    expect(
      preview({
        'kind': 'media',
        'files': [
          {'name': 'a.zip', 'size': 1},
        ],
      }),
      '📎 a.zip',
    );
    expect(
      preview({
        'kind': 'media',
        'files': [
          {'name': 'voice_1.m4a', 'size': 1},
        ],
      }),
      contains(strings.voice),
    );
  });

  test('group changes read missing fields safely', () {
    final change = GroupChange({'kind': 'member_added', 'status': 'ACTIVE'});
    expect(change.time.millisecondsSinceEpoch, 0);
    expect(change.peer, isEmpty);
  });
}
