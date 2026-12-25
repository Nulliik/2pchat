import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:twopchat_preview/groups/groups.dart';
import 'package:twopchat_preview/l10n/app_localizations.dart';
import 'package:twopchat_preview/messenger/message_notifier.dart';
import 'package:twopchat_preview/messenger/messenger_hub.dart';
import 'package:twopchat_preview/messenger/settings_dialog.dart';
import 'package:twopchat_preview/peer/peer_notifications.dart';
import 'package:twopchat_preview/profile/preview_profile.dart';
import 'package:twopchat_preview/update/update_page.dart';
import 'package:twopchat_preview/update/update_service.dart';

void main() {
  const channel = MethodChannel('2pchat/preview_notifications');
  const replyChannel = MethodChannel('2pchat/notification_reply');

  for (final granted in [true, false]) {
    testWidgets('notification switch follows the system answer: $granted', (
      tester,
    ) async {
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        channel,
        (call) async => call.method == 'enable' ? granted : null,
      );
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        replyChannel,
        (_) async => null,
      );
      final directory = Directory.systemTemp.createTempSync('2pchat-settings-');
      addTearDown(() => directory.deleteSync(recursive: true));
      final notifications = PeerNotifications(_TestProfile(directory));
      addTearDown(notifications.close);
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: SettingsDialog(notifications: notifications, background: null),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('settings-background')), findsNothing);

      await tester.runAsync(() async {
        await tester.tap(find.byKey(const ValueKey('settings-notifications')));
        await Future<void>.delayed(const Duration(milliseconds: 200));
      });
      await tester.pumpAndSettle();
      expect(notifications.enabled, granted);
      final tile = tester.widget<SwitchListTile>(
        find.byKey(const ValueKey('settings-notifications')),
      );
      expect(tile.value, granted);
      expect(tile.subtitle == null, granted);

      final reopened = PeerNotifications(_TestProfile(directory));
      addTearDown(reopened.close);
      await tester.runAsync(reopened.load);
      expect(reopened.enabled, granted);
    });
  }

  test('the version is that of the package', () {
    final line = File('pubspec.yaml')
        .readAsLinesSync()
        .firstWhere((line) => line.startsWith('version:'));
    expect(line.split(':').last.trim().split('+').first, appVersion);
  });

  test('an update is read, and every problem has its words', () {
    final update = AppUpdate({
      'version': '0.2.0',
      'page': 'https://github.com/x',
      'file': {'size': 5},
    });
    expect((update.version, update.notes, update.size), ('0.2.0', '', 5));
    for (final locale in AppLocalizations.supportedLocales) {
      final strings = lookupAppLocalizations(locale);
      final texts = {
        for (final problem in UpdateProblem.values)
          UpdatePage.problemText(strings, problem),
      };
      expect(texts, hasLength(UpdateProblem.values.length));
    }
  });

  test('a process without a window is in the background', () {
    expect(inForeground(AppLifecycleState.detached), isFalse);
    expect(inForeground(AppLifecycleState.paused), isFalse);
    expect(inForeground(AppLifecycleState.inactive), isFalse);
    expect(inForeground(AppLifecycleState.resumed), isTrue);
  });

  test('only a new local address counts as a network change', () {
    expect(networkAppeared(null, {'10.0.0.2'}), isFalse);
    expect(networkAppeared({'10.0.0.2'}, {'10.0.0.2'}), isFalse);
    expect(networkAppeared({'10.0.0.2'}, {}), isFalse);
    expect(networkAppeared({}, {'10.0.0.2'}), isTrue);
    expect(networkAppeared({'10.0.0.2'}, {'10.0.0.3'}), isTrue);
  });

  test('conversation preview settings inherit, override and persist', () async {
    final directory = Directory.systemTemp.createTempSync(
      '2pchat-notification-preferences-',
    );
    addTearDown(() => directory.deleteSync(recursive: true));
    const peer = 'peer:contact';
    const group = 'group:0123456789abcdef';
    final settings = PeerNotifications(_TestProfile(directory));
    await settings.load();

    expect(settings.showMessageTextFor(peer), isFalse);
    await settings.setShowMessageTextFor(peer, true);
    await settings.setShowMessageText(true);
    expect(settings.showMessageTextFor(peer), isTrue);
    expect(settings.showMessageTextFor(group), isTrue);

    await settings.setShowMessageTextFor(group, false);
    expect(settings.showMessageTextFor(group), isFalse);
    await settings.setShowMessageTextFor(peer, false);
    expect(settings.showMessageTextFor(peer), isFalse);
    expect(settings.showMessageTextFor(group), isFalse);
    await settings.setShowMessageText(false);
    expect(settings.showMessageTextFor(peer), isFalse);
    expect(settings.showMessageTextFor(group), isFalse);
    await settings.setShowMessageText(true);
    expect(settings.showMessageTextFor(peer), isTrue);
    expect(settings.showMessageTextFor(group), isTrue);
    await settings.setShowMessageText(false);
    expect(settings.showMessageTextFor(peer), isFalse);
    expect(settings.showMessageTextFor(group), isFalse);
    await settings.setShowMessageTextFor(peer, true);
    expect(settings.showMessageTextFor(peer), isTrue);
    expect(settings.showMessageTextFor(group), isFalse);
    await settings.forgetConversation(peer);
    expect(settings.showMessageTextFor(peer), isFalse);
    expect(settings.showMessageTextFor(group), isFalse);
    settings.close();

    final reopened = PeerNotifications(_TestProfile(directory));
    await reopened.load();
    expect(reopened.showMessageTextFor(peer), isFalse);
    expect(reopened.showMessageTextFor(group), isFalse);
    reopened.close();
  });

  test('notifications use the selected conversation preview setting', () async {
    final directory = Directory.systemTemp.createTempSync(
      '2pchat-notification-preview-',
    );
    addTearDown(() => directory.deleteSync(recursive: true));
    final sent = <Map<String, Object?>>[];
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'enable') return true;
      if (call.method == 'show') {
        sent.add((call.arguments as Map).cast<String, Object?>());
      }
      return null;
    });
    messenger.setMockMethodCallHandler(replyChannel, (_) async => null);
    addTearDown(() {
      messenger.setMockMethodCallHandler(channel, null);
      messenger.setMockMethodCallHandler(replyChannel, null);
    });

    final settings = PeerNotifications(_TestProfile(directory));
    addTearDown(settings.close);
    await settings.load();
    await settings.setShowMessageText(true);
    await settings.setShowMessageTextFor(
      PeerNotifications.groupConversation('group-id'),
      false,
    );
    expect(await settings.setEnabled(true), isTrue);
    await settings.show(
      genericMessage: 'New message',
      peer: '',
      title: 'Group',
      message: 'Private group message',
      conversation: PeerNotifications.groupConversation('group-id'),
    );

    expect(sent, hasLength(1));
    expect(sent.single['message'], 'New message');
    expect(sent.single['showText'], isFalse);
  });

  test('a reply typed in a notification is sent only when allowed', () async {
    final directory = Directory.systemTemp.createTempSync(
      '2pchat-notification-reply-',
    );
    addTearDown(() => directory.deleteSync(recursive: true));
    final settings = PeerNotifications(_TestProfile(directory));
    addTearDown(settings.close);
    await settings.load();
    final sent = <(String, String)>[];
    settings.replyHandler = (peer, text) async {
      sent.add((peer, text));
      return true;
    };
    // As MessageNotifications.kt calls it.
    Future<Object?> reply() async {
      const codec = StandardMethodCodec();
      final answer = await TestDefaultBinaryMessengerBinding
          .instance
          .defaultBinaryMessenger
          .handlePlatformMessage(
            replyChannel.name,
            codec.encodeMethodCall(
              const MethodCall('notificationReply', {
                'peer': 'peer',
                'text': ' hello ',
              }),
            ),
            null,
          );
      return codec.decodeEnvelope(answer!);
    }

    expect(await reply(), isFalse);
    expect(sent, isEmpty);
    await settings.setQuickReply(true);
    expect(await reply(), isTrue);
    expect(sent, [('peer', 'hello')]);
  });

  test('each chat has its own notice, which marks it as read', () async {
    final directory = Directory.systemTemp.createTempSync(
      '2pchat-notification-read-',
    );
    addTearDown(() => directory.deleteSync(recursive: true));
    final shown = <Object?>[];
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'enable') return true;
      if (call.method == 'show') {
        shown.add((call.arguments as Map)['conversation']);
      }
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final settings = PeerNotifications(_TestProfile(directory));
    addTearDown(settings.close);
    await settings.load();
    await settings.setEnabled(true);
    for (final conversation in ['peer:read-a', 'peer:read-b', 'peer:read-a']) {
      await settings.show(
        genericMessage: 'New message',
        peer: '',
        title: '',
        message: '',
        conversation: conversation,
      );
    }
    // The same chat not again at once, another one yes.
    expect(shown, ['peer:read-a', 'peer:read-b']);

    final read = <String>[];
    settings.readHandler = (conversation) async {
      read.add(conversation);
      return true;
    };
    const codec = StandardMethodCodec();
    final answer = await messenger.handlePlatformMessage(
      replyChannel.name,
      codec.encodeMethodCall(
        const MethodCall('notificationRead', {'conversation': 'peer:read-a'}),
      ),
      null,
    );
    expect(codec.decodeEnvelope(answer!), isTrue);
    expect(read, ['peer:read-a']);
  });

  testWidgets('returning to the application takes its notification back', (
    tester,
  ) async {
    final directory = Directory.systemTemp.createTempSync(
      '2pchat-notification-clear-',
    );
    addTearDown(() => directory.deleteSync(recursive: true));
    File('${directory.path}/peer-notifications-enabled').createSync();
    final calls = <String>[];
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call.method);
      return call.method == 'enable' ? true : null;
    });
    messenger.setMockMethodCallHandler(replyChannel, (_) async => null);
    addTearDown(() {
      messenger.setMockMethodCallHandler(channel, null);
      messenger.setMockMethodCallHandler(replyChannel, null);
    });
    final hub = _NotifierHub(_TestProfile(directory));
    final notifier = (await tester.runAsync(() => MessageNotifier.start(hub)))!;
    addTearDown(notifier.close);
    calls.clear();

    for (final state in [
      AppLifecycleState.inactive,
      AppLifecycleState.hidden,
      AppLifecycleState.paused,
    ]) {
      tester.binding.handleAppLifecycleStateChanged(state);
    }
    await tester.pump();
    expect(calls, isEmpty);

    for (final state in [
      AppLifecycleState.hidden,
      AppLifecycleState.inactive,
      AppLifecycleState.resumed,
    ]) {
      tester.binding.handleAppLifecycleStateChanged(state);
    }
    await tester.pump();
    expect(calls, ['clear']);
  });
}

class _NotifierHub implements MessengerHub {
  _NotifierHub(this.profile);

  @override
  final PreviewProfile profile;

  @override
  void Function(String peer)? onIncoming;

  @override
  late final Groups groups = Groups(this);

  @override
  bool isMuted(String peer) => false;

  @override
  HubThread? thread(String peer) => null;

  @override
  Future<void> nudge() async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _TestProfile extends PreviewProfile {
  const _TestProfile(this.folder);

  final Directory folder;

  @override
  Future<Directory> directory() async => folder;
}
