import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as path;
import 'package:twopchat_preview/chat/chat_workspace.dart';
import 'package:twopchat_preview/chat/sqlite_chat_store.dart';
import 'package:twopchat_preview/main.dart';
import 'package:twopchat_preview/messenger/file_transfer_files.dart';
import 'package:twopchat_preview/messenger/profile_avatar_crop.dart';
import 'package:twopchat_preview/network/network_settings.dart';
import 'package:twopchat_preview/onboarding/onboarding_page.dart';
import 'package:twopchat_preview/profile/preview_profile.dart';

import 'complete_profile.dart';

Future<void> eventually(Future<bool> Function() check) async {
  final deadline = DateTime.now().add(const Duration(seconds: 30));
  while (!await check()) {
    if (DateTime.now().isAfter(deadline)) fail('condition not reached');
    await Future<void>.delayed(const Duration(milliseconds: 50));
  }
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'a new profile is introduced, named and asked whether it may be found',
    (tester) async {
      final directory = await Directory.systemTemp.createTemp('2pchat-intro-');
      final profile = _TestProfile(directory);
      Widget app() => TwopchatApp(
        profile: profile,
        openStore: () => SqliteChatStore.open(
          path.join(directory.path, 'local_chats.sqlite3'),
        ),
      );
      Future<void> shown(Finder finder) => eventually(() async {
        await tester.pump(const Duration(milliseconds: 50));
        return finder.evaluate().isNotEmpty;
      });
      Future<void> tap(String key) async {
        await tester.tap(find.byKey(ValueKey(key)));
        await tester.pumpAndSettle();
      }

      await tester.pumpWidget(app());
      await shown(find.byType(OnboardingPage));
      await tester.pumpAndSettle();
      await tap('onboarding-next');
      await tap('onboarding-next');
      await tester.enterText(
        find.byKey(const ValueKey('onboarding-name')),
        'Anna',
      );
      // Without a picture the profile is not complete.
      await tap('onboarding-next');
      expect(
        find.byKey(const ValueKey('onboarding-route-direct')),
        findsNothing,
      );
      final picture = File(path.join(directory.path, 'face.png'));
      await tester.runAsync(
        () async => picture.writeAsBytes(await facePicture()),
      );
      debugChooseProfileImage = () async =>
          ChosenFile(picture.path, 'face.png', temporary: false);
      addTearDown(() => debugChooseProfileImage = null);
      await tester.tap(find.byKey(const ValueKey('onboarding-avatar')));
      await shown(find.byKey(const ValueKey('profile-crop-canvas')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('profile-crop-done')));
      await eventually(() async {
        await tester.pump(const Duration(milliseconds: 50));
        return find.byType(ProfileAvatarCropPage).evaluate().isEmpty;
      });
      await tester.pumpAndSettle();
      await tap('onboarding-next');
      // Ways to connect: direct and Yggdrasil are on, Tor is off.
      bool on(String key) =>
          tester.widget<SwitchListTile>(find.byKey(ValueKey(key))).value;
      expect(on('onboarding-route-direct'), isTrue);
      expect(on('onboarding-route-mesh'), isTrue);
      expect(on('onboarding-route-tor'), isFalse);
      // Without any the introduction cannot go on.
      await tap('onboarding-route-direct');
      await tap('onboarding-route-mesh');
      final next = find.byKey(const ValueKey('onboarding-next'));
      expect(tester.widget<FilledButton>(next).onPressed, isNull);
      // Direct only: no Yggdrasil process starts in the test.
      await tap('onboarding-route-direct');
      expect(tester.widget<FilledButton>(next).onPressed, isNotNull);
      await tap('onboarding-next');
      final address = find.byWidgetPredicate(
        (widget) =>
            widget is SelectableText &&
            RegExp(r'^Anna#[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}$')
                .hasMatch(widget.data ?? ''),
      );
      expect(address, findsOneWidget);
      // The user says no to being found.
      await tap('onboarding-discoverable');
      await tap('onboarding-next');
      await shown(find.byType(ChatWorkspace));
      expect(find.byType(OnboardingPage), findsNothing);
      expect(await OnboardingPage.needed(profile), isFalse);
      final settings = NetworkSettings(profile);
      await settings.load();
      expect(settings.discoverable, isFalse);
      expect(settings.mode, NetworkMode.any);

      // The next start goes straight to the chats.
      await tester.pumpWidget(const SizedBox());
      await tester.pumpAndSettle();
      // The engine of the first start closes in the background.
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(seconds: 3)),
      );
      await tester.pumpWidget(app());
      await shown(find.byType(ChatWorkspace));
      expect(find.byType(OnboardingPage), findsNothing);
      await tester.pumpWidget(const SizedBox());
    },
    skip: !Platform.isWindows,
  );
}

class _TestProfile extends PreviewProfile {
  const _TestProfile(this.folder);

  final Directory folder;

  @override
  Future<Directory> directory() async => folder;
}
