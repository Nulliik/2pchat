import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as path;
import 'package:twopchat_preview/chat/sqlite_chat_store.dart';
import 'package:twopchat_preview/lock/app_lock.dart';
import 'package:twopchat_preview/main.dart';
import 'package:twopchat_preview/onboarding/onboarding_page.dart';
import 'package:twopchat_preview/messenger/messenger_hub.dart';
import 'package:twopchat_preview/pictures/album_page.dart';
import 'package:twopchat_preview/messenger/file_transfer_files.dart';
import 'package:twopchat_preview/profile/preview_profile.dart';
import 'package:twopchat_preview/profile/sealed_text.dart';

import 'complete_profile.dart';

Future<void> eventually(Future<bool> Function() check) async {
  final deadline = DateTime.now().add(const Duration(seconds: 20));
  while (!await check()) {
    if (DateTime.now().isAfter(deadline)) fail('condition not reached');
    await Future<void>.delayed(const Duration(milliseconds: 50));
  }
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('the lock counts tries, waits, and keeps no code', (_) async {
    final directory = await Directory.systemTemp.createTemp('2pchat-lock-');
    addTearDown(() => directory.delete(recursive: true));
    final profile = _TestProfile(directory);
    var clock = DateTime(2026, 1, 1, 12);
    AppLock open() => AppLock(profile, now: () => clock);

    var lock = open();
    expect(lock.closed, isTrue, reason: 'nothing is shown before it is known');
    await lock.load();
    expect(lock.closed, isFalse);
    await expectLater(lock.setCode('123'), throwsArgumentError);
    await lock.setCode('кодик 1');
    expect(lock.numericCode, isFalse);
    expect(lock.codeLength, isNull);
    expect(await lock.setEraseCode('кодик 1'), isFalse);
    expect(await lock.setEraseCode('9999'), isTrue);
    expect(lock.eraseNumericCode, isTrue);
    expect(lock.eraseCodeLength, 4);
    await lock.setMinutes(5);
    expect(lock.closed, isFalse);
    final stored = await File('${directory.path}/app-lock').readAsString();
    expect(stored.contains('9999'), isFalse);
    expect(stored.contains(base64Encode(utf8.encode('9999'))), isFalse);
    expect(stored.contains('tries'), isFalse, reason: 'sealed');

    // Idle for the chosen time, and a clock set back, lock.
    clock = clock.add(const Duration(minutes: 4));
    lock.checkIdle();
    expect(lock.closed, isFalse);
    clock = clock.add(const Duration(minutes: 1));
    lock.checkIdle();
    expect(lock.closed, isTrue);
    expect(await lock.unlock('кодик 1'), UnlockResult.opened);
    clock = clock.subtract(const Duration(minutes: 1));
    lock.checkIdle();
    expect(lock.closed, isTrue);
    lock.dispose();

    // A restart locks, and does not forget wrong codes.
    lock = open();
    await lock.load();
    expect((lock.closed, lock.minutes, lock.hasEraseCode), (true, 5, true));
    expect(lock.numericCode, isFalse);
    expect(lock.eraseNumericCode, isTrue);
    expect(lock.eraseCodeLength, 4);
    for (var i = 0; i < 5; i++) {
      expect(await lock.unlock('nope$i'), UnlockResult.wrong);
    }
    expect(lock.wait, const Duration(seconds: 30));
    lock.dispose();
    lock = open();
    await lock.load();
    expect(await lock.unlock('кодик 1'), UnlockResult.wait);
    clock = clock.subtract(const Duration(days: 365));
    expect(lock.wait, const Duration(hours: 1), reason: 'limited');
    clock = clock.add(const Duration(days: 365, seconds: 30));
    expect(await lock.unlock('nope'), UnlockResult.wrong);
    expect(lock.wait, const Duration(seconds: 60));
    clock = clock.add(const Duration(seconds: 60));
    // Where settings are changed the code that erases is only a wrong one.
    var erased = 0;
    lock.onErase = () async => erased++;
    expect(await lock.confirm('9999'), isFalse);
    expect(erased, 0);
    clock = clock.add(const Duration(minutes: 5));
    expect(await lock.unlock('9999'), UnlockResult.erase);
    expect(erased, 1);
    expect(lock.closed, isTrue, reason: 'nothing was erased in this test');
    clock = clock.add(const Duration(hours: 1));
    expect(await lock.unlock('кодик 1'), UnlockResult.opened);
    expect(lock.wait, Duration.zero);
    await lock.disable();
    expect(File('${directory.path}/app-lock').existsSync(), isFalse);
    lock.dispose();

    lock = open();
    await lock.load();
    await lock.setCode('4826');
    await lock.setEraseCode('13579');
    expect(lock.usesNumericPad, isTrue);
    expect(lock.codeLength, 4);
    expect(lock.eraseNumericCode, isTrue);
    expect(lock.eraseCodeLength, 5);
    lock.dispose();

    lock = open();
    await lock.load();
    expect(lock.usesNumericPad, isTrue);
    expect(lock.codeLength, 4);
    expect(lock.eraseNumericCode, isTrue);
    expect(lock.eraseCodeLength, 5);
    await lock.disable();
    expect(File('${directory.path}/app-lock').existsSync(), isFalse);
    lock.dispose();

    final legacyFile = File('${directory.path}/app-lock');
    final legacyStore = SealedText(legacyFile, 'app-lock');
    Future<void> writeLegacyCode(String code) async {
      await legacyStore.save(
        jsonEncode({
          'salt': base64Encode(List<int>.filled(16, 7)),
          'code': base64Encode(utf8.encode(code)),
          'minutes': 1,
          'tries': 0,
        }),
      );
    }

    AppLock openLegacy() => AppLock(
      profile,
      now: () => clock,
      hash: (code, _) async => Uint8List.fromList(utf8.encode(code)),
    );

    await writeLegacyCode('old text code');
    lock = openLegacy();
    await lock.load();
    expect(lock.usesNumericPad, isFalse);
    expect(await lock.unlock('old text code'), UnlockResult.opened);
    expect(lock.numericCode, isFalse);
    await lock.disable();
    lock.dispose();

    await writeLegacyCode('4826');
    lock = openLegacy();
    await lock.load();
    expect(lock.usesNumericPad, isFalse);
    expect(await lock.unlock('4826'), UnlockResult.opened);
    expect(lock.usesNumericPad, isTrue);
    expect(lock.codeLength, 4);
    lock.dispose();
    lock = openLegacy();
    await lock.load();
    expect(lock.usesNumericPad, isTrue);
    expect(lock.codeLength, 4);
    await lock.disable();
    lock.dispose();
  }, skip: !Platform.isWindows);

  testWidgets('a locked application hides its screens, and one code erases', (
    tester,
  ) async {
    final directory = await Directory.systemTemp.createTemp('2pchat-locked-');
    final profile = _TestProfile(directory);
    var lock = AppLock(profile);
    await lock.load();
    await lock.setCode('1234');
    await lock.setEraseCode('6666');
    lock.dispose();
    await completeProfile(tester, profile);
    await tester.pumpWidget(
      TwopchatApp(
        profile: profile,
        introduce: false,
        openStore: () => SqliteChatStore.open(
          path.join(directory.path, 'local_chats.sqlite3'),
        ),
      ),
    );
    Future<void> shown(Finder finder) => eventually(() async {
      await tester.pump(const Duration(milliseconds: 50));
      return finder.evaluate().isNotEmpty;
    });
    final code = find.descendant(
      of: find.byKey(const ValueKey('lock-code')),
      matching: find.byType(TextField),
    );
    final settings = find.byIcon(Icons.settings_outlined);
    Future<void> enter(String text) async {
      await shown(code);
      await tester.enterText(code, text);
      await tester.tap(find.byKey(const ValueKey('lock-open')));
      await tester.pump();
    }

    await shown(code);
    await tester.pump(const Duration(seconds: 1));
    expect(settings, findsNothing);
    await enter('0000');
    await eventually(() async {
      await tester.pump(const Duration(milliseconds: 50));
      return find.byType(CircularProgressIndicator).evaluate().isEmpty;
    });
    expect(settings, findsNothing);
    await enter('1234');
    await shown(settings);

    // Lock it again from the settings, then give the code that erases.
    await tester.tap(
      find.descendant(of: find.byType(NavigationRail), matching: settings),
    );
    await shown(find.byKey(const ValueKey('settings-lock')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('settings-lock')));
    final dialog = find.descendant(
      of: find.byKey(const ValueKey('code')),
      matching: find.byType(TextField),
    );
    await shown(dialog);
    await tester.enterText(dialog, '1234');
    await tester.tap(find.byKey(const ValueKey('code-ok')));
    await shown(find.byKey(const ValueKey('lock-now')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('lock-now')));
    await shown(code);
    expect(settings, findsNothing);
    expect(find.byKey(const ValueKey('settings-lock')), findsNothing);
    final identity = File('${directory.path}/profile-key.dpapi');
    final before = await identity.readAsBytes();
    await enter('6666');
    await eventually(() async {
      await tester.pump(const Duration(milliseconds: 50));
      // Nothing of the profile is left: it starts anew.
      return find.byKey(const ValueKey('lock-code')).evaluate().isEmpty &&
          find.byType(OnboardingPage).evaluate().isNotEmpty;
    });
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(File('${directory.path}/app-lock').existsSync(), isFalse);
    expect(await identity.readAsBytes(), isNot(before));
    await tester.pumpWidget(const SizedBox());
  }, skip: !Platform.isWindows);

  testWidgets('albums and compared fingerprints are stored', (_) async {
    final directory = await Directory.systemTemp.createTemp('2pchat-album-');
    final profile = _TestProfile(directory);
    var hub = await MessengerHub.open(profile);
    addTearDown(() async {
      await hub.close();
      await directory.delete(recursive: true);
    });
    final friend = base64Encode(List.filled(32, 3));
    await hub.saveContact(friend, 'Friend');
    final files = <ChosenFile>[];
    for (var i = 0; i < 3; i++) {
      final file = File('${directory.path}/part$i.bin');
      await file.writeAsBytes([i, 1, 2, 3]);
      files.add(ChosenFile(file.path, 'part$i.bin', temporary: false));
    }
    await hub.sendAlbum(friend, (
      items: <AlbumItem>[for (final file in files) (file: file, png: null)],
      caption: 'trip',
    ));
    final parts = (await hub.page(friend)).messages.reversed.toList();
    expect(parts.map((p) => p.file!.album!.index), [0, 1, 2]);
    expect(parts.map((p) => p.file!.album!.count).toSet(), {3});
    expect(parts.map((p) => p.file!.album!.id).toSet(), hasLength(1));
    expect(parts.map((p) => p.file!.label), ['trip', '', '']);
    expect(parts[1].id, '${parts[0].file!.album!.id}_1');

    // One file left of an album is an ordinary file.
    await hub.sendAlbum(friend, (
      items: <AlbumItem>[(file: files.first, png: null)],
      caption: '',
    ));
    expect((await hub.page(friend)).messages.first.file!.album, isNull);

    await hub.setVerified(friend, true);
    await expectLater(hub.askVerification(friend), throwsA(anything));
    expect(
      (await hub.page(friend)).messages.any((m) => m.notice),
      isFalse,
      reason: 'nobody was asked',
    );
    await expectLater(
      hub.answerVerification(friend, right: false),
      throwsA(anything),
    );
    expect(hub.isVerified(friend), isFalse, reason: 'the own decision stays');
    await hub.setVerified(friend, true);
    await hub.close();
    hub = await MessengerHub.open(profile);
    expect(hub.isVerified(friend), isTrue);
    expect(hub.thread(friend)!.verified, isTrue);
    await hub.removeContact(friend);
    expect(hub.isVerified(friend), isFalse);
  }, skip: !Platform.isWindows);
}

class _TestProfile extends PreviewProfile {
  const _TestProfile(this.folder);

  final Directory folder;

  @override
  Future<Directory> directory() async => folder;
}
