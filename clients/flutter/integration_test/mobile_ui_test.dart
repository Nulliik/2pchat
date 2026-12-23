import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart' show RenderRepaintBoundary;
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:twopchat_preview/chat/chat_workspace.dart';
import 'package:twopchat_preview/chat/conversation_actions.dart';
import 'package:twopchat_preview/chat/conversation_preferences.dart';
import 'package:twopchat_preview/chat/sqlite_chat_store.dart';
import 'package:twopchat_preview/groups/group_details_page.dart';
import 'package:twopchat_preview/groups/group_dialogs.dart';
import 'package:twopchat_preview/groups/group_models.dart';
import 'package:twopchat_preview/groups/group_page.dart';
import 'package:twopchat_preview/groups/group_person.dart';
import 'package:twopchat_preview/groups/group_poll.dart';
import 'package:twopchat_preview/groups/group_shared.dart';
import 'package:twopchat_preview/groups/group_text.dart';
import 'package:twopchat_preview/l10n/app_localizations.dart';
import 'package:twopchat_preview/lock/app_lock.dart';
import 'package:twopchat_preview/lock/lock_screen.dart';
import 'package:twopchat_preview/media/gif_sheet.dart';
import 'package:twopchat_preview/media/video_editor.dart';
import 'package:twopchat_preview/media/video_page.dart';
import 'package:twopchat_preview/media/video_transcoder.dart';
import 'package:twopchat_preview/messenger/contact_chat_page.dart';
import 'package:twopchat_preview/messenger/contact_details.dart';
import 'package:twopchat_preview/messenger/contact_menu.dart';
import 'package:twopchat_preview/messenger/file_transfer_files.dart';
import 'package:twopchat_preview/messenger/message_actions.dart';
import 'package:twopchat_preview/messenger/message_search.dart';
import 'package:twopchat_preview/messenger/messenger_hub.dart';
import 'package:twopchat_preview/messenger/network_state.dart';
import 'package:twopchat_preview/messenger/pair_page.dart';
import 'package:twopchat_preview/messenger/profile_avatar_crop.dart';
import 'package:twopchat_preview/messenger/profile_dialog.dart';
import 'package:twopchat_preview/messenger/settings_dialog.dart';
import 'package:twopchat_preview/messenger/settings_page.dart';
import 'package:twopchat_preview/messenger/storage_page.dart';
import 'package:twopchat_preview/network/network_debugger_page.dart';
import 'package:twopchat_preview/network/network_page.dart';
import 'package:twopchat_preview/network/traffic_page.dart';
import 'package:twopchat_preview/onboarding/onboarding_page.dart';
import 'package:twopchat_preview/peer/peer_notifications.dart';
import 'package:twopchat_preview/pictures/album_page.dart';
import 'package:twopchat_preview/pictures/cutout.dart';
import 'package:twopchat_preview/pictures/cutout_page.dart';
import 'package:twopchat_preview/pictures/picture_editor.dart';
import 'package:twopchat_preview/profile/preview_profile.dart';
import 'package:twopchat_preview/stickers/sticker_sheet.dart';
import 'package:twopchat_preview/theme/twopchat_theme.dart';
import 'package:twopchat_preview/update/update_page.dart';
import 'package:twopchat_preview/update/update_service.dart';
import 'package:twopchat_preview/wallpaper/wallpaper_page.dart';
import 'package:twopchat_preview/wallpaper/chat_wallpapers.dart';

import 'sample_media.dart';

// Run with --dart-define=MOBILE_GALLERY=true to save the Flutter frames
// in the app's temporary mobile-gallery directory. MOBILE_SECOND_HALF=true
// resumes at the mesh settings on devices that cannot finish a long run.
// Use a disposable emulator. Android's native identity belongs to the app.
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('mobile screens and dialogs', (t) async {
    final dir = await Directory.systemTemp.createTemp('mobile-ui');
    final profile = _Profile(dir);
    final hub = await MessengerHub.open(profile);
    addTearDown(() async {
      await hub.close();
      await dir.delete(recursive: true);
    });
    final store = await SqliteChatStore.open('${dir.path}/local.sqlite3');
    addTearDown(store.close);
    final prefs = ConversationPreferences(profile, owner: hub.fingerprint);
    addTearDown(prefs.dispose);
    final lock = AppLock(profile);
    addTearDown(lock.dispose);
    final notifications = PeerNotifications(profile);
    await notifications.load();
    addTearDown(notifications.close);
    final updates = UpdateService(hub);
    addTearDown(updates.dispose);
    final peer = base64Encode(List.filled(32, 9));
    await hub.saveContact(peer, 'Александр Александрович Петров');
    await hub.saveOwnProfile(hub.ownProfile.copyWith(name: 'Анна'));
    final message = await hub.store.receive(
      peer,
      'a' * 32,
      'Проверка действий с сообщением',
    );
    final local = await store.createConversation('Заметки');
    await store.appendMessage(local.id, 'Тестовое сообщение');
    final group = await hub.groups.create(
      'Длинное название группы для проверки',
      name: 'Анна',
      tor: false,
      people: const [],
    );
    final recorder = ui.PictureRecorder();
    Canvas(recorder).drawColor(Colors.blue, BlendMode.src);
    final picture = await recorder.endRecording().toImage(220, 180);
    final bytes = (await picture.toByteData(format: ui.ImageByteFormat.png))!
        .buffer
        .asUint8List();
    final file = await File('${dir.path}/test.png').writeAsBytes(bytes);
    final chosen = ChosenFile(file.path, 'test.png', temporary: false);
    void back() {}
    final boundary = GlobalKey();
    var index = 0;
    Future<void> capture(String name) async {
      if (!const bool.fromEnvironment('MOBILE_GALLERY')) return;
      await t.pump(const Duration(milliseconds: 250));
      final render =
          boundary.currentContext!.findRenderObject()! as RenderRepaintBoundary;
      final image = await render.toImage(pixelRatio: 1.5);
      final png = await image.toByteData(format: ui.ImageByteFormat.png);
      image.dispose();
      final folder = await Directory(
        '${Directory.systemTemp.path}/mobile-gallery',
      ).create();
      final label = name
          .replaceAll('SettingsSection.', '')
          .replaceAll(' ', '-');
      await File(
        '${folder.path}/${(++index).toString().padLeft(2, '0')}-$label.png',
      ).writeAsBytes(png!.buffer.asUint8List());
    }

    const base = Scaffold();
    Future<void> check(
      String name,
      Widget page, [
      void Function(BuildContext)? open,
    ]) async {
      debugPrint('MOBILE_UI $name');
      await t.pumpWidget(
        MaterialApp(
          key: UniqueKey(),
          theme: twopchatTheme(Brightness.light),
          darkTheme: twopchatTheme(Brightness.dark),
          builder: (context, child) =>
              RepaintBoundary(key: boundary, child: child),
          locale: const Locale('ru'),
          supportedLocales: AppLocalizations.supportedLocales,
          localizationsDelegates: const [
            AppLocalizations.delegate,
            ...GlobalMaterialLocalizations.delegates,
          ],
          home: page,
        ),
      );
      await t.pump(const Duration(milliseconds: 150));
      if (open != null) {
        open(t.element(find.byType(Scaffold).first));
        await t.pump();
      }
      await t.pump(const Duration(milliseconds: 450));
      await capture(name);
      expect(t.takeException(), isNull, reason: name);
    }

    Future<void> tapKey(String key) async {
      final found = find.byKey(ValueKey(key));
      await t.ensureVisible(found);
      await t.pump(const Duration(milliseconds: 350));
      await t.tap(found);
      await t.pump();
      await t.pump(const Duration(milliseconds: 450));
      expect(t.takeException(), isNull, reason: key);
    }

    if (!const bool.fromEnvironment('MOBILE_SECOND_HALF')) {
      await check('intro', OnboardingPage(hub: hub, onDone: back));
      final intro = t.element(find.byType(OnboardingPage));
      final strings = AppLocalizations.of(intro);
      debugPrint(
        'Viewport ${MediaQuery.sizeOf(intro)} text ${MediaQuery.textScalerOf(intro).scale(16)}',
      );
      for (var i = 1; i < 5; i++) {
        debugPrint('MOBILE_UI intro-$i');
        await t.tap(find.byKey(const ValueKey('onboarding-next')));
        await t.pump();
        await t.pump(const Duration(milliseconds: 550));
        final progress = find.text(strings.onboardingStep(i + 1, 5));
        for (var j = 0; j < 30 && progress.evaluate().isEmpty; j++) {
          await t.pump(const Duration(milliseconds: 100));
        }
        expect(progress, findsOneWidget);
        await t.pump(const Duration(milliseconds: 400));
        await capture('intro-$i');
        expect(t.takeException(), isNull);
      }
      await check('home', ChatWorkspace(store: store, hub: hub));
      debugPrint('MOBILE_UI local');
      await tapKey('chat-${local.id}');
      await capture('local');
      expect(find.text('Тестовое сообщение'), findsOneWidget);
      await check(
        'contact',
        ContactChatPage(
          hub: hub,
          peer: peer,
          preferences: prefs,
          notifications: notifications,
          onBack: back,
        ),
      );
      await tapKey('contact-menu');
      await tapKey('contact-notification-preview');
      expect(
        notifications.showMessageTextFor(
          PeerNotifications.peerConversation(peer),
        ),
        isTrue,
      );
      await check(
        'group',
        GroupPage(
          hub: hub,
          group: group,
          preferences: prefs,
          notifications: notifications,
          onGone: back,
          onOpenPeer: (_, _) {},
          onOpenGroup: (_) {},
          onBack: back,
        ),
      );
      await check(
        'group details',
        GroupDetailsPage(hub: hub, group: group, notifications: notifications),
      );
      expect(find.text('Длинное название группы для проверки'), findsOneWidget);
      expect(find.byKey(const ValueKey('group-tab-media')), findsOneWidget);
      expect(find.byKey(const ValueKey('group-tab-files')), findsOneWidget);
      expect(find.byKey(const ValueKey('group-tab-links')), findsOneWidget);
      expect(find.byKey(const ValueKey('group-tab-voice')), findsOneWidget);
      expect(find.byKey(const ValueKey('group-tab-people')), findsOneWidget);
      expect(
        notifications.showMessageTextFor(
          PeerNotifications.groupConversation(group),
        ),
        isFalse,
      );
      expect(
        find.byKey(const ValueKey('group-notification-preview')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('group-settings-notification-preview')),
        findsNothing,
      );
      expect(find.byKey(const ValueKey('group-wallpaper')), findsOneWidget);
      expect(
        find.byKey(const ValueKey('group-settings-wallpaper')),
        findsNothing,
      );
      await tapKey('group-wallpaper');
      await t.pump(const Duration(milliseconds: 450));
      expect(find.byType(WallpaperPage), findsOneWidget);
      await t.ensureVisible(find.byKey(const ValueKey('wallpaper-aurora')));
      await t.tap(find.byKey(const ValueKey('wallpaper-aurora')));
      for (
        var i = 0;
        i < 100 && find.text('Затемнение').evaluate().isEmpty;
        i++
      ) {
        await t.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
        await t.pump();
      }
      await t.pumpAndSettle();
      expect(find.text('Затемнение'), findsOneWidget);
      await t.ensureVisible(find.byKey(const ValueKey('wallpaper-both')));
      await t.tap(find.byKey(const ValueKey('wallpaper-both')));
      await t.pumpAndSettle();
      expect(find.byType(WallpaperPage), findsNothing);
      final savedGroupWallpaper = await hub.groups.details(group);
      expect(savedGroupWallpaper.wallpaper, isNotEmpty);
      final sharedWallpaperMark = savedGroupWallpaper.wallpaper;
      final localWallpaperKey = ChatWallpapers.groupKey(group);
      unawaited(
        Navigator.of(t.element(find.byType(GroupDetailsPage))).push<void>(
          MaterialPageRoute<void>(
            builder: (_) => WallpaperPage(
              wallpapers: hub.wallpapers,
              peer: localWallpaperKey,
              initial: ChatWallpaper(
                meta: sharedWallpaperMark,
                dim: savedGroupWallpaper.dim,
                blur: savedGroupWallpaper.blur,
              ),
              picture: hub.groups.picture(
                group,
                sharedWallpaperMark,
                wallpaper: true,
              ),
              localOnly: true,
              apply: ({png, required dim, required blur}) => hub.wallpapers
                  .setLocal(localWallpaperKey, png: png, dim: dim, blur: blur),
            ),
          ),
        ),
      );
      await t.pumpAndSettle();
      expect(find.text('Только для меня'), findsOneWidget);
      await t.ensureVisible(find.byKey(const ValueKey('wallpaper-aurora')));
      await t.tap(find.byKey(const ValueKey('wallpaper-aurora')));
      for (
        var i = 0;
        i < 100 && find.text('Затемнение').evaluate().isEmpty;
        i++
      ) {
        await t.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
        await t.pump();
      }
      await t.pumpAndSettle();
      expect(find.text('Затемнение'), findsOneWidget);
      await t.ensureVisible(find.byKey(const ValueKey('wallpaper-both')));
      await t.tap(find.byKey(const ValueKey('wallpaper-both')));
      await t.pumpAndSettle();
      expect(find.byType(WallpaperPage), findsNothing);
      expect((await hub.groups.details(group)).wallpaper, sharedWallpaperMark);
      final restoredWallpapers = ChatWallpapers(profile, hub.engine);
      await restoredWallpapers.loadOne(localWallpaperKey);
      expect(restoredWallpapers.of(localWallpaperKey).own, isTrue);
      expect(
        restoredWallpapers.of(localWallpaperKey).dim,
        savedGroupWallpaper.dim,
      );
      expect(
        restoredWallpapers.of(localWallpaperKey).blur,
        savedGroupWallpaper.blur,
      );
      expect(await restoredWallpapers.picture(localWallpaperKey), isNotNull);
      restoredWallpapers.dispose();
      await check(
        'group reopened with local wallpaper',
        GroupPage(
          hub: hub,
          group: group,
          preferences: prefs,
          notifications: notifications,
          onGone: back,
          onOpenPeer: (_, _) {},
          onOpenGroup: (_) {},
          onBack: back,
        ),
      );
      expect(
        find.byWidgetPredicate(
          (widget) => widget is WallpaperBackground && widget.picture != null,
        ),
        findsOneWidget,
      );
      await check(
        'group details after local wallpaper',
        GroupDetailsPage(hub: hub, group: group, notifications: notifications),
      );
      await tapKey('group-open-settings');
      expect(
        find.byKey(const ValueKey('group-settings-notification-preview')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('group-settings-wallpaper')),
        findsNothing,
      );
      await tapKey('group-settings-notification-preview');
      expect(
        notifications.showMessageTextFor(
          PeerNotifications.groupConversation(group),
        ),
        isTrue,
      );
      await tapKey('group-settings-notification-preview');
      expect(
        notifications.showMessageTextFor(
          PeerNotifications.groupConversation(group),
        ),
        isFalse,
      );
      expect(find.byKey(const ValueKey('group-connections')), findsNothing);
      Navigator.of(
        t.element(
          find.byKey(const ValueKey('group-settings-notification-preview')),
        ),
      ).pop();
      await t.pump(const Duration(milliseconds: 350));
      expect(find.byKey(const ValueKey('group-more-actions')), findsOneWidget);
      final groupStrings = AppLocalizations.of(
        t.element(find.byType(Scaffold).last),
      );
      await tapKey('group-more-actions');
      expect(find.byKey(const ValueKey('group-log')), findsOneWidget);
      await tapKey('group-log');
      expect(find.text(groupStrings.groupLog), findsOneWidget);
      Navigator.of(t.element(find.text(groupStrings.groupLog))).pop();
      await t.pump(const Duration(milliseconds: 350));
      await check('pair', PairPage(hub: hub));
      await check(
        'profile',
        base,
        (c) => showDialog<void>(
          context: c,
          builder: (_) => ProfileDialog(hub: hub),
        ),
      );
      await check('crop', ProfileAvatarCropPage(bytes: bytes));
      await check('lock', LockScreen(lock: lock));
      await check(
        'settings dialog',
        base,
        (c) => showDialog<void>(
          context: c,
          builder: (_) =>
              SettingsDialog(notifications: notifications, background: false),
        ),
      );
      for (final section in [null, ...SettingsSection.values]) {
        await check(
          'settings $section',
          SettingsPage(
            notifications: notifications,
            background: false,
            onBack: back,
            section: section,
            locale: const Locale("ru"),
            profileName: "Анна",
            onStorage: back,
            onProfile: back,
            onErase: back,
            onLock: back,
            onNetwork: back,
            onTor: back,
            onTraffic: back,
            onTrackers: back,
            onYggdrasil: back,
            onNetworkReset: back,
            onNetworkDebugger: back,
            updates: updates,
            onAccentChanged: (_) {},
            onLocaleChanged: (_) {},
            onThemeModeChanged: (_) {},
            onAmoledChanged: (_) {},
            onReduceMotionChanged: (_) {},
          ),
        );
      }
      await check('storage', StoragePage(hub: hub));
      expect(hub.autoReceiveMiB, 0);
      debugPrint('MOBILE_UI auto receive');
      await tapKey('auto-receive');
      await capture('auto receive');
      await tapKey('auto-receive-5');
      expect(hub.autoReceiveMiB, 5);
      final choices = jsonDecode(
        await File('${dir.path}/contact-choices.json').readAsString(),
      ) as Map;
      expect(choices['autoReceiveMiB'], 5);
      await tapKey('auto-receive');
      await tapKey('auto-receive-0');
      expect(hub.autoReceiveMiB, 0);
      await check('network', NetworkPage(hub: hub));
      await check('reset', NetworkResetPage(hub: hub));
      await check('debug', NetworkDebuggerPage(hub: hub));
    } else {
      index = 25;
    }
    await check('mesh', MeshPeersPage(hub: hub));
    await check('ygg', YggdrasilSettingsPage(hub: hub));
    await check('tor', TorSettingsPage(hub: hub));
    await check('trackers', TrackersPage(settings: hub.network));
    await check('traffic', TrafficPage(usage: hub.traffic));
    await check('update', UpdatePage(updates: updates));
    index++; // Reserve frame 32 for the wallpaper preview.
    await check('album', AlbumPage(files: [chosen, chosen]));
    await check('crop sticker', CutoutPage(cutout: await Cutout.of(picture)));
    await check('editor', PictureEditor(image: picture));
    await check(
      'video',
      VideoPage(title: 'Тест', open: () async => throw StateError('missing')),
    );
    final video = await File('${dir.path}/sample.mp4')
        .writeAsBytes(base64Decode(sampleVideo));
    await check(
      'video editor',
      VideoEditor(
        path: video.path,
        name: 'video.mp4',
        size: await video.length(),
        transcoder: VideoTranscoder(discard: (_) async {}),
      ),
    );

    await check(
      'actions',
      base,
      (c) => showMessageActions(c, message!, mayForward: true),
    );
    await check(
      'conversation actions',
      base,
      (c) => showConversationActions(c, pinned: false, muted: false),
    );
    await check('recipient', base, (c) => chooseRecipient(c, hub, file: false));
    await check(
      'member',
      base,
      (c) => showGroupPerson(
        c,
        hub: hub,
        group: group,
        fingerprint: hub.fingerprint,
        name: 'Анна',
      ),
    );
    await check(
      'invite',
      base,
      (c) => showGroupInvite(
        c,
        hub,
        GroupInvite({
          'id': 'b' * 32,
          'from': peer,
          'title': 'Приглашение',
          'members': 3,
        }),
      ),
    );
    await check(
      'details',
      base,
      (c) => showContactDetails(c, hub: hub, peer: peer),
    );
    await check('route', base, (c) => showContactRoute(c, hub, peer));
    await check('network', base, (c) => showNetworkState(c, hub, peer));
    await check('fingerprint', base, (c) => showFingerprint(c, hub, peer));
    await check(
      'search',
      base,
      (c) => showMessageSearch(c, hub: hub, peer: peer),
    );
    await check('new group', base, (c) => showNewGroup(c, hub));
    await check('poll', base, askForPoll);
    await check('shared', base, (c) => showGroupShared(c, hub.groups, group));
    await check(
      'group search',
      base,
      (c) => showGroupSearch(c, hub.groups, group),
    );
    await check('stickers', base, (c) => chooseSticker(c, hub));
    await check('GIF', base, (c) => chooseSavedGif(c, hub.gifs));
    await check('lock settings', base, (c) => openLockSettings(c, lock));
    index = 31;
    await check(
      'wallpaper',
      WallpaperPage(wallpapers: hub.wallpapers, peer: peer),
    );
    await t.pumpWidget(const SizedBox());
    await t.pump(const Duration(milliseconds: 500));
    debugPrint('MOBILE_UI finished');
  }, skip: !Platform.isAndroid);
}

class _Profile extends PreviewProfile {
  const _Profile(this.dir);
  final Directory dir;
  @override
  Future<Directory> directory() async => dir;
}
