import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as path;
import 'package:twopchat_preview/chat/chat_workspace.dart';
import 'package:twopchat_preview/chat/message_bubble.dart';
import 'package:twopchat_preview/chat/sqlite_chat_store.dart';
import 'package:twopchat_preview/engine/engine_service.dart';
import 'package:twopchat_preview/groups/group_models.dart';
import 'package:twopchat_preview/groups/groups.dart';
import 'package:twopchat_preview/l10n/app_localizations.dart';
import 'package:twopchat_preview/messenger/file_transfer_files.dart';
import 'package:twopchat_preview/messenger/messenger_hub.dart';
import 'package:twopchat_preview/peer/peer_message_store.dart';
import 'package:twopchat_preview/peer/peer_routes.dart';
import 'package:twopchat_preview/profile/preview_profile.dart';

import 'complete_profile.dart';

/// On a device the bot runs on the computer, behind a socket; see
/// tool/group_bot_bridge.py.
const _bridge = String.fromEnvironment('BOT_BRIDGE');

/// The same engine in a process of its own, without a window.
class Bot {
  Bot._(this._write, this._stop, this.host);

  static Future<Bot> start(String folder) async {
    if (_bridge.isNotEmpty) {
      final parts = _bridge.split(':');
      final socket = await Socket.connect(parts.first, int.parse(parts.last));
      return _listen(
        Bot._(socket.writeln, socket.close, parts.first),
        socket.cast<List<int>>(),
      );
    }
    final process = await Process.start(
      'go',
      ['run', './cmd/engine-bot', folder],
      workingDirectory: path.normalize(
        path.join(Directory.current.path, '../../2pchatGO/android/core-go'),
      ),
    );
    process.stderr.transform(utf8.decoder).listen(debugPrint);
    return _listen(
      Bot._(process.stdin.writeln, () async {
        await process.stdin.close();
        await process.exitCode.timeout(
          const Duration(seconds: 10),
          onTimeout: () {
            process.kill();
            return 0;
          },
        );
      }, '127.0.0.1'),
      process.stdout,
    );
  }

  static Future<Bot> _listen(Bot bot, Stream<List<int>> output) async {
    final ready = Completer<Map>();
    output.transform(utf8.decoder).transform(const LineSplitter()).listen((
      line,
    ) {
      final message = jsonDecode(line) as Map;
      if (message['fingerprint'] != null) {
        ready.complete(message);
      } else if (message['n'] case final int n) {
        final reply = bot._replies.remove(n);
        message['error'] == null
            ? reply?.complete(message['result'])
            : reply?.completeError(StateError('${message['error']}'));
      }
    });
    final hello = await ready.future.timeout(const Duration(minutes: 3));
    bot.fingerprint = hello['fingerprint'] as String;
    bot.port = hello['port'] as int;
    return bot;
  }

  final void Function(Object?) _write;
  final Future<void> Function() _stop;
  final String host;
  final _replies = <int, Completer<Object?>>{};
  late final String fingerprint;
  late final int port;
  int _last = 0;

  Future<Object?> call(String command, [Map<String, Object?> args = const {}]) {
    final n = ++_last;
    final reply = _replies[n] = Completer<Object?>();
    _write(jsonEncode({'n': n, 'cmd': command, ...args}));
    return reply.future.timeout(const Duration(seconds: 60));
  }

  Future<Object?> run(String group, Map<String, Object?> action) =>
      call('do', {'group': group, 'do': action});

  Future<List<Map>> posts(String group) async =>
      ((await call('posts', {'group': group})) as List? ?? const [])
          .cast<Map>();

  Future<void> stop() => _stop();
}

Future<void> eventually(
  String what,
  FutureOr<bool> Function() check, {
  WidgetTester? tester,
  Duration timeout = const Duration(seconds: 40),
}) async {
  final deadline = DateTime.now().add(timeout);
  while (!await check()) {
    if (DateTime.now().isAfter(deadline)) fail('$what: not in time');
    if (tester != null) await tester.pump();
    await Future<void>.delayed(const Duration(milliseconds: 60));
  }
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('a group with another engine', (tester) async {
    final directory = await Directory.systemTemp.createTemp('2pchat-groups-');
    final folder = await Directory.systemTemp.createTemp('2pchat-bot-');
    final bot = await Bot.start(folder.path);
    var hub = await MessengerHub.open(_TestProfile(directory));
    final store = await SqliteChatStore.open(
      path.join(directory.path, 'workspace.sqlite3'),
    );
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      await bot.stop();
      await store.close();
      await hub.close();
      await directory.delete(recursive: true).catchError((_) => directory);
      await folder.delete(recursive: true).catchError((_) => folder);
    });
    addTearDown(() => tester.binding.setSurfaceSize(null));
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);

    expect(hub.groups.on, isTrue);
    await bot.call('contacts', {
      'contacts': [
        {
          'fingerprint': hub.fingerprint,
          'route': 'direct',
          'endpoints': ['127.0.0.1:${hub.directPort}'],
        },
      ],
    });
    await hub.saveContact(
      bot.fingerprint,
      'Bot',
      route: PeerRoute.direct,
      endpoints: ['${bot.host}:${bot.port}'],
    );

    Future<void> show() async {
      await tester.binding.setSurfaceSize(const Size(1100, 760));
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: const [
            AppLocalizations.delegate,
            ...GlobalMaterialLocalizations.delegates,
          ],
          home: ChatWorkspace(key: ValueKey(hub), store: store, hub: hub),
        ),
      );
      await tester.pumpAndSettle();
    }

    Finder key(String name) => find.byKey(ValueKey(name));
    Future<void> tap(Finder finder) async {
      // Rows out of sight are not built.
      for (var i = 0; i < 40 && finder.evaluate().isEmpty; i++) {
        await tester.drag(
          find.byType(Scrollable).last,
          Offset(0, i < 20 ? -200 : 200),
        );
        await tester.pumpAndSettle();
      }
      await tester.ensureVisible(finder);
      await tester.pumpAndSettle();
      await tester.tap(finder);
      await tester.pumpAndSettle();
    }

    Future<void> appears(Finder finder) => eventually(
      '$finder',
      () => finder.evaluate().isNotEmpty,
      tester: tester,
    );

    // Create it through the screens and invite the contact.
    await show();
    await tap(key('new-group'));
    expect(tester.widget<FilledButton>(key('group-create')).onPressed, isNull);
    await tester.enterText(key('group-name'), 'Our group');
    await tester.enterText(key('group-my-name'), 'Me');
    await tester.pumpAndSettle();
    await tap(key('group-contact-${bot.fingerprint}'));
    // Tor is marked before, the other choice is there too.
    final radios = tester.widget<RadioGroup<bool>>(
      find.byType(RadioGroup<bool>),
    );
    expect(radios.groupValue, isTrue);
    await tap(key('group-create'));
    await eventually(
      'the group',
      () =>
          hub.groups.rows.isNotEmpty &&
          key('group-title').evaluate().isNotEmpty,
      tester: tester,
    );
    expect(find.text('Our group'), findsWidgets);
    final group = hub.groups.rows.single.id;

    // The other side sees the invite and joins.
    late Map invite;
    await eventually('the invite', () async {
      final list = (await bot.call('groups')) as Map;
      final invites = (list['invites'] as List).cast<Map>();
      if (invites.isEmpty) return false;
      invite = invites.single;
      return true;
    }, tester: tester);
    expect(invite['title'], 'Our group');
    await bot.call('accept', {'id': invite['id'], 'name': 'Robot'});
    await eventually(
      'the bot is a member',
      () async => ((await hub.groups.details(
        group,
      )).people).any((p) => p.fingerprint == bot.fingerprint && !p.invited),
      tester: tester,
    );
    await eventually('the bot may write', () async {
      final info = (await bot.call('group', {'group': group})) as Map;
      return info['canPost'] == true;
    }, tester: tester);

    // Text in both directions, a reply, a reaction, an edit.
    await tester.enterText(key('contact-draft'), 'Hello, robot');
    await tester.pump();
    await tap(key('contact-send'));
    await appears(find.text('Hello, robot'));
    late Map hello;
    await eventually('the bot reads it', () async {
      final posts = await bot.posts(group);
      if (posts.isEmpty) return false;
      hello = posts.last;
      return hello['text'] == 'Hello, robot';
    }, tester: tester);
    await bot.run(group, {
      'do': 'react',
      'event': hello['id'],
      'text': '👍',
      'on': true,
    });
    final answer = await bot.run(group, {
      'do': 'text',
      'text': 'Hello, @Me',
      'event': hello['id'],
    }) as String;
    await appears(find.text('Hello, @Me'));
    // Beside what others write is who wrote it.
    expect(key('group-author-${bot.fingerprint}'), findsWidgets);
    await appears(find.text('👍'));
    await appears(find.text('Me: Hello, robot'));
    // Shown with the name this user gave, not that of the group.
    expect(find.text('Bot'), findsWidgets);
    expect(find.text('Robot'), findsNothing);
    await bot.run(group, {'do': 'edit', 'event': answer, 'text': 'Hello, Me'});
    await appears(find.text('Hello, Me'));
    await bot.run(group, {'do': 'typing', 'on': true});
    await appears(find.textContaining('typing…'));

    // The actions of a message.
    await tester.longPress(find.text('Hello, Me'));
    await tester.pumpAndSettle();
    expect(key('group-edit'), findsNothing);
    await tap(key('group-pin'));
    await appears(key('group-pinned'));
    await eventually('pinned there', () async {
      return (await bot.posts(group))
          .any((p) => p['id'] == answer && p['pinned'] == true);
    }, tester: tester);

    // A poll, from the attachment panel.
    await tap(key('contact-attach'));
    await tap(find.text('Poll'));
    await tester.enterText(key('poll-question'), 'Which?');
    await tester.enterText(key('poll-option-0'), 'One');
    await tester.enterText(key('poll-option-1'), 'Two');
    await tester.pumpAndSettle();
    await tap(key('poll-create'));
    await appears(find.text('Which?'));
    late Map poll;
    await eventually('the poll', () async {
      final posts = await bot.posts(group);
      poll = posts.last;
      return poll['kind'] == 'poll';
    }, tester: tester);
    await bot.run(group, {'do': 'vote', 'event': poll['id'], 'option': 1});
    await tap(key('vote-1'));
    await appears(find.text('2 votes'));

    // A file, fetched when the user asks for it.
    final notes = 'some notes ' * 1000;
    final media = await bot.run(group, {
      'do': 'media',
      'files': [
        {'data': base64Encode(utf8.encode(notes)), 'name': 'notes.txt'},
      ],
    }) as String;
    await appears(find.text('notes.txt'));
    await tap(key('download-$media'));
    await eventually('the file', () async {
      final posts = (await hub.groups.posts(group)).posts;
      return posts.any((p) => p.id == media && p.files.single.complete);
    }, tester: tester);
    final copy = path.join(directory.path, 'copy.txt');
    await hub.groups.export(group, media, 0, copy);
    expect(await File(copy).readAsString(), notes);
    await hub.groups.sendFiles(group, [
      {'data': base64Encode(utf8.encode('from here')), 'name': 'here.txt'},
    ], caption: 'look');
    await eventually('sent there', () async {
      return (await bot.posts(group))
          .any((p) => p['text'] == 'look' && (p['files'] as List).length == 1);
    }, tester: tester);
    await appears(find.text('look'));

    // A member is named.
    await tester.enterText(key('contact-draft'), 'ask @ro');
    await appears(key('mention-${bot.fingerprint}'));
    await tap(key('mention-${bot.fingerprint}'));
    expect(
      tester.widget<TextField>(key('contact-draft')).controller!.text,
      'ask @Robot ',
    );
    expect(key('mention-${bot.fingerprint}'), findsNothing);
    await tap(key('contact-send'));
    await eventually('the bot is named', () async {
      final list = ((await bot.call('groups')) as Map)['groups'] as List;
      return (list.single as Map)['mention'] == true;
    }, tester: tester);

    // A member is named in the caption of a picture too.
    final picture = File(path.join(directory.path, 'face.png'));
    await picture.writeAsBytes((await tester.runAsync(facePicture))!);
    debugChooseFiles = (_) async => [
      ChosenFile(picture.path, 'face.png', temporary: false),
    ];
    addTearDown(() => debugChooseFiles = null);
    await tap(key('contact-attach'));
    await tap(find.text('Gallery'));
    await appears(key('editor-caption'));
    await tester.enterText(key('editor-caption'), 'with @ro');
    await appears(key('mention-${bot.fingerprint}'));
    await tap(key('mention-${bot.fingerprint}'));
    expect(
      tester.widget<TextField>(key('editor-caption')).controller!.text,
      'with @Robot ',
    );
    await tap(key('editor-done'));
    await eventually('the caption names the bot', () async {
      return (await bot.posts(group)).any(
        (p) => p['text'] == 'with @Robot' && (p['files'] as List).length == 1,
      );
    }, tester: tester);

    // Forwarded to a group, to a contact, and from there.
    final second = await hub.groups.create(
      'Second',
      name: 'Me',
      tor: false,
      people: const [],
    );
    Future<void> forward(String message, String to) async {
      final bubble = find.descendant(
        of: find.byType(MessageBubble),
        matching: find.text(message),
      );
      await tester.scrollUntilVisible(
        bubble,
        200,
        scrollable: find.descendant(
          of: key('contact-history'),
          matching: find.byType(Scrollable),
        ),
      );
      await tester.ensureVisible(bubble);
      await tester.pumpAndSettle();
      await tester.longPress(bubble);
      await tester.pumpAndSettle();
      await tap(key('group-forward'));
      await tap(key('forward-$to'));
    }

    Future<bool> inSecond(bool Function(GroupPost post) test) async =>
        (await hub.groups.posts(second)).posts.any(test);
    await forward('Hello, Me', second);
    await eventually(
      'text in the other group',
      () => inSecond((p) => p.text == 'Hello, Me'),
      tester: tester,
    );
    await forward('notes.txt', second);
    late GroupPost there;
    await eventually(
      'a file in the other group',
      () => inSecond((p) {
        there = p;
        return p.files.length == 1 && p.files.single.name == 'notes.txt';
      }),
      tester: tester,
    );
    final again = path.join(directory.path, 'again.txt');
    await hub.groups.export(second, there.id, 0, again);
    expect(await File(again).readAsString(), notes);
    await forward('look', bot.fingerprint);
    late PeerMessage sent;
    await eventually('a file for the contact', () async {
      final messages = (await hub.page(bot.fingerprint)).messages;
      if (messages.isEmpty) return false;
      sent = messages.first;
      return sent.file?.name == 'here.txt' && sent.file?.label == 'look';
    }, tester: tester);
    await hub.forward(bot.fingerprint, sent, GroupFileRef.peerOf(second));
    await eventually(
      'and back',
      () => inSecond(
        (p) => p.text == 'look' && p.files.single.name == 'here.txt',
      ),
      tester: tester,
    );
    // Not if the contact asks for that.
    await hub.askNotToForward(bot.fingerprint, true);
    final before = (await hub.groups.posts(second)).posts.length;
    await hub.forward(bot.fingerprint, sent, GroupFileRef.peerOf(second));
    expect((await hub.groups.posts(second)).posts, hasLength(before));
    await hub.groups.run(second, 'resign');
    await hub.groups.refresh();

    // All files of the group lead to their messages.
    await tap(key('group-info'));
    await tap(key('group-tab-files'));
    await appears(key('shared-$media-0-notes.txt'));
    await tap(key('shared-$media-0-notes.txt'));
    await appears(key('group-title'));
    expect(find.text('Media, files and links'), findsNothing);
    // And a member to the chat with it.
    await tap(key('group-info'));
    await tap(key('group-tab-people'));
    await tap(key('person-${bot.fingerprint}'));
    expect(find.text('here.txt'), findsNothing); // a file is no media
    await tester.tap(find.text('Files'));
    await appears(find.text('here.txt'));
    await tester.tap(find.byType(BackButton).last);
    await tester.pumpAndSettle();
    await tester.tap(find.byType(BackButton).last);
    await tester.pumpAndSettle();
    // Also from a message.
    await tap(
      find
          .descendant(
            of: find.byType(MessageBubble),
            matching: find.text('Bot'),
          )
          .first,
    );
    await tester.tap(find.text('Files'));
    await appears(find.text('here.txt'));
    await tap(find.text('here.txt'));
    expect(key('group-title'), findsNothing);
    await appears(find.text('look'));
    await tap(key('group-$group'));
    await tap(key('group-info'));
    await tap(key('group-tab-people'));
    await tap(key('person-${bot.fingerprint}'));
    await tap(key('person-chat'));
    expect(key('group-title'), findsNothing);
    expect(find.text('here.txt'), findsOneWidget);
    await tap(key('group-$group'));
    await appears(key('group-title'));

    // Of someone who is no contact, what they sent in the group.
    await hub.removeContact(bot.fingerprint);
    await tap(key('group-info'));
    await tap(key('group-tab-people'));
    await tap(key('person-${bot.fingerprint}'));
    expect(key('person-chat'), findsNothing);
    await tester.tap(find.text('Files'));
    await appears(key('shared-$media-0-notes.txt'));
    expect(find.text('here.txt'), findsNothing); // from here
    await tap(key('shared-$media-0-notes.txt'));
    await appears(key('group-title'));
    await hub.saveContact(
      bot.fingerprint,
      'Bot',
      route: PeerRoute.direct,
      endpoints: ['${bot.host}:${bot.port}'],
    );

    // What is unread, and a restart.
    await tester.pumpWidget(const SizedBox.shrink());
    final own = hub.fingerprint;
    await hub.close();
    // Nothing on the disk says who the two are, or where they meet.
    await for (final file in directory.list(recursive: true)) {
      if (file is! File) continue;
      final bytes = latin1.decode(await file.readAsBytes());
      for (final text in [bot.fingerprint, own, '${bot.host}:${bot.port}']) {
        expect(bytes.contains(text), isFalse, reason: file.path);
      }
    }
    await bot.run(group, {'do': 'text', 'text': 'while you were away'});
    hub = await MessengerHub.open(_TestProfile(directory));
    await eventually('caught up', () {
      final row = hub.groups.row(group);
      return row?.unread == 1 && row?.last?.text == 'while you were away';
    });
    await show();
    expect(hub.groups.row(group)!.title, 'Our group');
    await tap(key('group-$group'));
    await appears(find.text('while you were away'));
    await eventually(
      'read',
      () => hub.groups.row(group)?.unread == 0,
      tester: tester,
    );

    // Search, from the top of the thread.
    await tap(key('group-search'));
    await tester.enterText(key('group-search-text'), 'hello, r');
    await appears(find.text('Hello, robot'));
    await tester.tap(find.byType(BackButton).last);
    await tester.pumpAndSettle();

    // Details: rights, log, choices; all fits a narrow window with large text.
    await bot.run(group, {
      'do': 'text',
      'text': List.generate(
        30,
        (index) => 'https://example.com/scroll-$index',
      ).join(' '),
    });
    await eventually(
      'shared links are available',
      () async =>
          (await hub.groups.posts(group)).posts
              .any((post) => post.text.contains('scroll-29')),
      tester: tester,
    );
    await tap(key('group-info'));
    await tester.tap(key('group-tab-links'));
    await tester.pumpAndSettle();
    expect(key('group-profile-title'), findsOneWidget);
    final outer = tester.state<ScrollableState>(
      find
          .descendant(
            of: find.byType(NestedScrollView),
            matching: find.byType(Scrollable),
          )
          .first,
    );
    expect(outer.position.pixels, 0);
    await tester.drag(
      find
          .descendant(
            of: key('group-shared-links'),
            matching: find.byType(Scrollable),
          )
          .first,
      const Offset(0, -400),
    );
    await tester.pumpAndSettle();
    expect(outer.position.pixels, greaterThan(0));
    expect(tester.takeException(), isNull);
    await tap(key('group-tab-people'));
    await tap(key('person-${bot.fingerprint}'));
    await tap(key('person-menu'));
    await tap(key('person-moderator'));
    await appears(find.textContaining('moderator'));
    await eventually('the bot knows', () async {
      final info = (await bot.call('group', {'group': group})) as Map;
      return info['role'] == 'MODERATOR' && info['canPin'] == true;
    }, tester: tester);
    // The card fits a narrow window with large text.
    await tester.binding.setSurfaceSize(const Size(320, 640));
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    tester.platformDispatcher.clearTextScaleFactorTestValue();
    await tester.binding.setSurfaceSize(const Size(1100, 760));
    await tester.pumpAndSettle();
    await tester.tap(find.byType(BackButton).last);
    await tester.pumpAndSettle();
    await tap(key('group-more-actions'));
    await tap(key('group-open-settings'));
    await tap(key('group-settings-connections'));
    await tap(key('group-contacts'));
    await tap(key('group-connections-save'));
    await eventually(
      'the choice is kept',
      () async => !(await hub.groups.details(group)).tor,
      tester: tester,
    );
    await tester.tap(find.byType(BackButton).last);
    await tester.pumpAndSettle();
    await tap(key('group-more-actions'));
    await tap(key('group-log'));
    await appears(find.textContaining('Bot'));
    await tester.tap(find.byType(BackButton).last);
    await tester.pumpAndSettle();
    await tester.binding.setSurfaceSize(const Size(320, 640));
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    await tester.drag(find.byType(ListView).last, const Offset(0, -3000));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    tester.platformDispatcher.clearTextScaleFactorTestValue();
    await tester.binding.setSurfaceSize(const Size(1100, 760));
    await tester.pumpAndSettle();

    // The owner cannot just leave; the group ends for everyone.
    await tap(key('group-more-actions'));
    await tap(key('group-leave'));
    await appears(find.textContaining('owner first'));
    await eventually(
      'nothing covers the last row',
      () => find.byType(SnackBar).evaluate().isEmpty,
      tester: tester,
    );
    await tap(key('group-more-actions'));
    await tap(key('group-end'));
    await tap(key('group-sure'));
    await eventually(
      'gone here',
      () => hub.groups.row(group) == null,
      tester: tester,
    );
    await eventually('gone there', () async {
      final list = ((await bot.call('groups')) as Map)['groups'] as List;
      return list.isEmpty || (list.single as Map)['state'] == 'left';
    }, tester: tester);

    // The other way round: an invite is shown, and declined or accepted.
    final theirs = await bot.call('create', {
      'title': 'Theirs',
      'name': 'Robot',
      'people': [
        {'fingerprint': hub.fingerprint, 'name': 'Me'},
      ],
    }) as String;
    await eventually(
      'the invite',
      () => hub.groups.invites.isNotEmpty,
      tester: tester,
    );
    await tester.pumpAndSettle();
    await appears(key('invite-${hub.groups.invites.single.id}'));
    await tester.ensureVisible(key('invite-accept'));
    await tester.pumpAndSettle();
    await tester.tap(key('invite-accept'));
    await tester.pump();
    await appears(key('group-my-name'));
    expect(hub.groups.row(theirs), isNull);
    await tester.enterText(key('group-my-name'), 'Me');
    await tester.pump();
    await tester.tap(key('group-join'));
    await eventually(
      'joined',
      () => hub.groups.row(theirs)?.state == GroupState.active,
      tester: tester,
    );
    await tester.enterText(key('contact-draft'), 'I am in');
    await tester.pump();
    await tap(key('contact-send'));
    await eventually('heard', () async {
      return (await bot.posts(theirs)).any((p) => p['text'] == 'I am in');
    }, tester: tester);
    await tap(key('group-info'));
    // People can go on in another group.
    await tap(key('group-more-actions'));
    await tap(key('group-again'));
    expect(find.text('Theirs'), findsOneWidget);
    expect(
      tester
          .widget<CheckboxListTile>(key('group-contact-${bot.fingerprint}'))
          .value,
      isTrue,
    );
    await tester.enterText(key('group-my-name'), 'Me');
    await tester.pumpAndSettle();
    await tap(key('group-create'));
    await eventually(
      'the new group',
      () =>
          hub.groups.rows.length == 2 &&
          key('group-title').evaluate().isNotEmpty,
      tester: tester,
    );
    await tester.pumpAndSettle();
    expect(key('group-again'), findsNothing);
    await tap(key('group-$theirs'));
    await tap(key('group-info'));
    await tap(key('group-more-actions'));
    await tap(key('group-leave'));
    await tap(key('group-sure'));
    await eventually(
      'left',
      () => hub.groups.row(theirs) == null,
      tester: tester,
    );
    await eventually('the owner knows', () async {
      final info = (await bot.call('group', {'group': theirs})) as Map;
      return (info['people'] as List).length == 1;
    }, tester: tester);
  }, timeout: const Timeout(Duration(minutes: 8)));

  test(
    'the key of the groups is not replaced when it cannot be read',
    () async {
      final directory = await Directory.systemTemp.createTemp('2pchat-key-');
      addTearDown(() => directory.delete(recursive: true));
      final key = GroupKey(_TestProfile(directory));
      final first = await key.load();
      expect(base64Decode(first), hasLength(32));
      expect(await key.load(), first);
      final file = File(path.join(directory.path, 'group-key'));
      expect(
        utf8.decode(await file.readAsBytes(), allowMalformed: true),
        isNot(contains(first)),
      );
      await file.writeAsBytes(Uint8List(40));
      await expectLater(key.load(), throwsA(anything));
      expect(await file.readAsBytes(), Uint8List(40));
    },
  );
}

class _TestProfile extends PreviewProfile {
  const _TestProfile(this.folder);

  final Directory folder;

  @override
  Future<Directory> directory() async => folder;
}
