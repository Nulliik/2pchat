import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as path;
import 'package:twopchat_preview/chat/conversation_actions.dart';
import 'package:twopchat_preview/chat/conversation_preferences.dart';
import 'package:twopchat_preview/chat/peer_chat_actions.dart';
import 'package:twopchat_preview/l10n/app_localizations.dart';
import 'package:twopchat_preview/messenger/messenger_hub.dart';
import 'package:twopchat_preview/profile/preview_profile.dart';

void main() {
  testWidgets('peer menu adds clear-history and delete-chat actions', (
    tester,
  ) async {
    await _openMenu(tester, peerConversation: true);

    expect(find.text('Закрепить чат'), findsOneWidget);
    expect(find.text('Отключить уведомления'), findsOneWidget);
    expect(find.text('Очистить историю'), findsOneWidget);
    expect(find.text('Удалить чат'), findsOneWidget);
  });

  testWidgets('group menu keeps only pin and notification actions', (
    tester,
  ) async {
    await _openMenu(tester, peerConversation: false);

    expect(find.text('Закрепить чат'), findsOneWidget);
    expect(find.text('Отключить уведомления'), findsOneWidget);
    expect(find.text('Очистить историю'), findsNothing);
    expect(find.text('Удалить чат'), findsNothing);
  });

  test('removing a conversation forgets its saved draft and pin', () async {
    final root = await Directory.systemTemp.createTemp('2pchat-prefs-');
    addTearDown(() => root.delete(recursive: true));
    const peer = 'AQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQE=';
    final key = ConversationPreferences.peerKey(peer);
    final folder = Directory(path.join(root.path, 'conversation-preferences'))
      ..createSync(recursive: true);
    await File(path.join(folder.path, '$key.draft')).writeAsString('saved');
    await File(path.join(folder.path, '$key.pin')).create();

    final preferences = ConversationPreferences(_TestProfile(root));
    addTearDown(preferences.dispose);
    await preferences.load();
    expect(preferences.hasDraft(key), isTrue);
    expect(preferences.isPinned(key), isTrue);

    await preferences.removeConversation(key);

    expect(preferences.hasDraft(key), isFalse);
    expect(preferences.isPinned(key), isFalse);
    expect(await File(path.join(folder.path, '$key.draft')).exists(), isFalse);
    expect(await File(path.join(folder.path, '$key.pin')).exists(), isFalse);
  });

  testWidgets('cancel keeps history and never invokes its deletion callback', (
    tester,
  ) async {
    var clears = 0;
    var result = true;
    await _mount(
      tester,
      onOpenClear: () async {
        result = await confirmAndClearPeerHistory(
          tester.element(find.byKey(const ValueKey('host'))),
          peer: 'peer',
          clearHistory: (_) async {
            clears++;
            return const HistoryClearResult(
              historyCleared: true,
              attachmentsCleaned: true,
              listRefreshed: true,
            );
          },
        );
      },
    );

    await tester.tap(find.text('open clear'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(TextButton, 'Отмена'));
    await tester.pumpAndSettle();

    expect(result, isFalse);
    expect(clears, 0);
  });

  testWidgets('confirmed clear reports when attachment cleanup is incomplete', (
    tester,
  ) async {
    var clears = 0;
    await _mount(
      tester,
      onOpenClear: () async {
        await confirmAndClearPeerHistory(
          tester.element(find.byKey(const ValueKey('host'))),
          peer: 'peer',
          clearHistory: (_) async {
            clears++;
            return const HistoryClearResult(
              historyCleared: true,
              attachmentsCleaned: false,
              listRefreshed: true,
            );
          },
        );
      },
    );

    await tester.tap(find.text('open clear'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Очистить историю'));
    await tester.pumpAndSettle();

    expect(clears, 1);
    expect(find.textContaining('некоторые вложения'), findsOneWidget);
  });

  testWidgets('cancelled delete leaves the contact and saved state untouched', (
    tester,
  ) async {
    final openChat = ValueNotifier(true);
    addTearDown(openChat.dispose);
    var deletes = 0;
    var savedStateRemovals = 0;
    var notificationRemovals = 0;
    var viewChanges = 0;
    late PeerChatDeletionOutcome outcome;

    await _mount(
      tester,
      openChat: openChat,
      onOpenDelete: () async {
        outcome = await confirmAndDeletePeerChat(
          tester.element(find.byKey(const ValueKey('host'))),
          peer: 'peer',
          deleteChat: (_) async {
            deletes++;
            return const ChatDeletionResult(
              historyCleared: true,
              contactRemoved: true,
              attachmentsCleaned: true,
              contactStateCleaned: true,
              listRefreshed: true,
            );
          },
          removeSavedState: (_) async {
            savedStateRemovals++;
            return true;
          },
          removeNotificationOverride: (_) async {
            notificationRemovals++;
          },
          onDeleted: (_) => viewChanges++,
        );
      },
    );

    await tester.tap(find.text('open delete'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(TextButton, 'Отмена'));
    await tester.pumpAndSettle();

    expect(outcome, PeerChatDeletionOutcome.cancelled);
    expect(deletes, 0);
    expect(savedStateRemovals, 0);
    expect(notificationRemovals, 0);
    expect(viewChanges, 0);
    expect(find.text('chat open'), findsOneWidget);
  });

  testWidgets('partial delete reports cleared history and retains open chat', (
    tester,
  ) async {
    final openChat = ValueNotifier(true);
    addTearDown(openChat.dispose);
    var removedFromView = false;
    var savedStateRemoved = false;
    var overrideRemoved = false;
    late PeerChatDeletionOutcome outcome;
    await _mount(
      tester,
      openChat: openChat,
      onOpenDelete: () async {
        outcome = await confirmAndDeletePeerChat(
          tester.element(find.byKey(const ValueKey('host'))),
          peer: 'peer',
          deleteChat: (_) async => throw ChatDeletionException(
            StateError('address book unavailable'),
            historyCleared: true,
          ),
          removeSavedState: (_) async {
            savedStateRemoved = true;
            return true;
          },
          removeNotificationOverride: (_) async {
            overrideRemoved = true;
          },
          onDeleted: (_) {
            removedFromView = true;
            openChat.value = false;
          },
        );
      },
    );

    await tester.tap(find.text('open delete'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Удалить чат'));
    await tester.pumpAndSettle();

    expect(outcome, PeerChatDeletionOutcome.historyClearedContactRetained);
    expect(removedFromView, isFalse);
    expect(find.text('chat open'), findsOneWidget);
    expect(savedStateRemoved, isFalse);
    expect(overrideRemoved, isFalse);
    expect(find.textContaining('контакт не удалось удалить'), findsOneWidget);
  });

  testWidgets(
    'contact removal with cleanup failure still closes and cleans up',
    (tester) async {
      final openChat = ValueNotifier(true);
      addTearDown(openChat.dispose);
      var removedFromView = false;
      var savedStateRemoved = false;
      var overrideRemoved = false;
      late PeerChatDeletionOutcome outcome;

      await _mount(
        tester,
        openChat: openChat,
        onOpenDelete: () async {
          outcome = await confirmAndDeletePeerChat(
            tester.element(find.byKey(const ValueKey('host'))),
            peer: 'peer',
            deleteChat: (_) async => throw ChatDeletionException(
              StateError('profile cleanup failed'),
              historyCleared: true,
              contactRemoved: true,
            ),
            removeSavedState: (_) async {
              savedStateRemoved = true;
              return true;
            },
            removeNotificationOverride: (_) async {
              overrideRemoved = true;
            },
            onDeleted: (_) {
              removedFromView = true;
              openChat.value = false;
            },
          );
        },
      );

      await tester.tap(find.text('open delete'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, 'Удалить чат'));
      await tester.pumpAndSettle();

      expect(outcome, PeerChatDeletionOutcome.deletedWithWarnings);
      expect(removedFromView, isTrue);
      expect(find.text('chat list'), findsOneWidget);
      expect(savedStateRemoved, isTrue);
      expect(overrideRemoved, isTrue);
      expect(find.textContaining('Чат удалён, но'), findsOneWidget);
    },
  );

  testWidgets('successful delete closes the view and removes local settings', (
    tester,
  ) async {
    final openChat = ValueNotifier(true);
    addTearDown(openChat.dispose);
    var removedFromView = false;
    var savedStateRemoved = false;
    var notificationOverrideRemoved = false;
    late PeerChatDeletionOutcome outcome;

    await _mount(
      tester,
      openChat: openChat,
      onOpenDelete: () async {
        outcome = await confirmAndDeletePeerChat(
          tester.element(find.byKey(const ValueKey('host'))),
          peer: 'peer',
          deleteChat: (_) async => const ChatDeletionResult(
            historyCleared: true,
            contactRemoved: true,
            attachmentsCleaned: true,
            contactStateCleaned: true,
            listRefreshed: true,
          ),
          removeSavedState: (_) async {
            savedStateRemoved = true;
            return true;
          },
          removeNotificationOverride: (_) async {
            notificationOverrideRemoved = true;
          },
          onDeleted: (_) {
            removedFromView = true;
            openChat.value = false;
          },
        );
      },
    );

    await tester.tap(find.text('open delete'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Удалить чат'));
    await tester.pumpAndSettle();

    expect(outcome, PeerChatDeletionOutcome.deleted);
    expect(removedFromView, isTrue);
    expect(find.text('chat list'), findsOneWidget);
    expect(savedStateRemoved, isTrue);
    expect(notificationOverrideRemoved, isTrue);
  });
}

Future<void> _mount(
  WidgetTester tester, {
  Future<void> Function()? onOpenClear,
  Future<void> Function()? onOpenDelete,
  ValueNotifier<bool>? openChat,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      locale: const Locale('ru'),
      localizationsDelegates: const [
        AppLocalizations.delegate,
        ...GlobalMaterialLocalizations.delegates,
      ],
      supportedLocales: AppLocalizations.supportedLocales,
      home: Scaffold(
        body: Builder(
          builder: (context) => Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextButton(
                  key: const ValueKey('host'),
                  onPressed: () {},
                  child: const Text('host'),
                ),
                TextButton(
                  onPressed: onOpenClear == null
                      ? () => confirmAndClearPeerHistory(
                          context,
                          peer: 'peer',
                          clearHistory: (_) async => const HistoryClearResult(
                            historyCleared: true,
                            attachmentsCleaned: true,
                            listRefreshed: true,
                          ),
                        )
                      : () => onOpenClear(),
                  child: const Text('open clear'),
                ),
                TextButton(
                  onPressed: onOpenDelete == null
                      ? () => confirmAndDeletePeerChat(
                          context,
                          peer: 'peer',
                          deleteChat: (_) async => const ChatDeletionResult(
                            historyCleared: true,
                            contactRemoved: true,
                            attachmentsCleaned: true,
                            contactStateCleaned: true,
                            listRefreshed: true,
                          ),
                          removeSavedState: (_) async => true,
                          removeNotificationOverride: (_) async {},
                          onDeleted: (_) {},
                        )
                      : () => onOpenDelete(),
                  child: const Text('open delete'),
                ),
                if (openChat != null)
                  ValueListenableBuilder<bool>(
                    valueListenable: openChat,
                    builder: (context, isOpen, _) =>
                        Text(isOpen ? 'chat open' : 'chat list'),
                  ),
              ],
            ),
          ),
        ),
      ),
    ),
  );
}

Future<void> _openMenu(
  WidgetTester tester, {
  required bool peerConversation,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      locale: const Locale('ru'),
      localizationsDelegates: const [
        AppLocalizations.delegate,
        ...GlobalMaterialLocalizations.delegates,
      ],
      supportedLocales: AppLocalizations.supportedLocales,
      home: Scaffold(
        body: Center(
          child: Builder(
            builder: (context) => TextButton(
              onPressed: () => showConversationActions(
                context,
                pinned: false,
                muted: false,
                peerConversation: peerConversation,
              ),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('open'));
  await tester.pumpAndSettle();
}

class _TestProfile extends PreviewProfile {
  const _TestProfile(this.root);

  final Directory root;

  @override
  Future<Directory> directory() async => root;
}
