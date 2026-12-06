import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:twopchat_preview/l10n/app_localizations.dart';
import 'package:twopchat_preview/messenger/chat_files.dart';
import 'package:twopchat_preview/messenger/messenger_hub.dart';
import 'package:twopchat_preview/messenger/storage_page.dart';
import 'package:twopchat_preview/peer/peer_message_store.dart';
import 'package:twopchat_preview/profile/preview_profile.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('files of chats are removed by kind; their messages stay', (
    tester,
  ) async {
    final directory = await Directory.systemTemp.createTemp('2pchat-space-');
    final hub = await MessengerHub.open(_TestProfile(directory));
    addTearDown(() async {
      await hub.close();
      await directory.delete(recursive: true);
    });
    final friend = base64Encode(List.filled(32, 7));
    await hub.saveContact(friend, 'Friend');
    Future<PeerMessage> receive(String name, int size) async =>
        (await hub.store.receiveFile(
          friend,
          PeerMessageStore.newId(),
          jsonEncode({'file_name': name, 'file_size': size}),
          FileState.ready,
        )).message!;
    final photo = await receive('beach.png', 4096);
    await receive('clip.mp4', 8192);
    final report = await receive('report.pdf', 1000);
    // Waiting files are not complete here, so not counted.
    await hub.store.receiveFile(
      friend,
      PeerMessageStore.newId(),
      jsonEncode({'file_name': 'later.png', 'file_size': 50}),
      FileState.offered,
    );

    final files = await hub.chatFiles();
    expect(files[ChatFileKind.media], (count: 2, bytes: 12288));
    expect(files[ChatFileKind.files], (count: 1, bytes: 1000));
    expect(files[ChatFileKind.voice], isNull);

    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('en'),
        supportedLocales: AppLocalizations.supportedLocales,
        localizationsDelegates: const [
          AppLocalizations.delegate,
          ...GlobalMaterialLocalizations.delegates,
        ],
        home: StoragePage(hub: hub),
      ),
    );
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 500)),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('2 files'), findsOneWidget);
    expect(find.textContaining('1 file ·'), findsOneWidget);
    final voice = find.byKey(const ValueKey('storage-remove-voice'));
    expect(tester.widget<TextButton>(voice).onPressed, isNull);

    await tester.tap(find.byKey(const ValueKey('storage-remove-media')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('storage-remove-confirm')));
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 500)),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('Freed'), findsOneWidget);

    // The messages stay, and say what happened.
    final left = {
      for (final message in (await hub.page(friend)).messages)
        message.id: message.file!.state,
    };
    expect(left[photo.id], FileState.removed);
    expect(left[report.id], FileState.ready);
    expect(left, hasLength(4));
    final after = await hub.chatFiles();
    expect(after[ChatFileKind.media], isNull);
    expect(after[ChatFileKind.files], (count: 1, bytes: 1000));

    final usage = await measureProfile(directory);
    expect(usage.messages, greaterThan(0));
    await tester.pumpWidget(const SizedBox());
  }, skip: !Platform.isWindows);
}

class _TestProfile extends PreviewProfile {
  const _TestProfile(this.folder);

  final Directory folder;

  @override
  Future<Directory> directory() async => folder;
}
