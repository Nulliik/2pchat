import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:twopchat_preview/l10n/app_localizations.dart';
import 'package:twopchat_preview/messenger/message_notifier.dart';
import 'package:twopchat_preview/messenger/messenger_hub.dart';
import 'package:twopchat_preview/messenger/settings_dialog.dart';
import 'package:twopchat_preview/peer/peer_notifications.dart';
import 'package:twopchat_preview/profile/preview_profile.dart';

void main() {
  const channel = MethodChannel('2pchat/preview_notifications');

  for (final granted in [true, false]) {
    testWidgets('notification switch follows the system answer: $granted', (
      tester,
    ) async {
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        channel,
        (call) async => call.method == 'enable' ? granted : null,
      );
      final directory = Directory.systemTemp.createTempSync('2pchat-settings-');
      addTearDown(() => directory.deleteSync(recursive: true));
      final notifications = PeerNotifications(_TestProfile(directory));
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
      await tester.runAsync(reopened.load);
      expect(reopened.enabled, granted);
    });
  }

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
}

class _TestProfile extends PreviewProfile {
  const _TestProfile(this.folder);

  final Directory folder;

  @override
  Future<Directory> directory() async => folder;
}
