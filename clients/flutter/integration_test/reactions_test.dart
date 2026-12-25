import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:twopchat_preview/messenger/messenger_hub.dart';
import 'package:twopchat_preview/profile/preview_profile.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('several reactions are kept, and one is taken back', (_) async {
    final directory = await Directory.systemTemp.createTemp('2pchat-react-');
    final hub = await MessengerHub.open(_TestProfile(directory));
    addTearDown(() async {
      await hub.close();
      await directory.delete(recursive: true);
    });
    final friend = base64Encode(List.filled(32, 3));
    await hub.saveContact(friend, 'Friend');
    await hub.send(friend, 'hello');
    Future<List<({String emoji, bool mine})>> reactions() async =>
        (await hub.page(friend)).messages.first.reactions;
    Future<List<String>> waiting() async => [
      for (final control in await hub.store.controls(friend))
        if (control.kind == 'reaction' || control.kind == 'unreact')
          control.id.substring(0, control.id.indexOf(':')) +
              control.id.substring(control.id.lastIndexOf(':')),
    ];

    for (final emoji in ['👍', '❤️', '🎉']) {
      await hub.react(friend, (await hub.page(friend)).messages.first, emoji);
    }
    expect(await reactions(), [
      (emoji: '👍', mine: true),
      (emoji: '❤️', mine: true),
      (emoji: '🎉', mine: true),
    ]);
    // The same one again takes it back: the peer, offline, was never told of
    // it, so nothing about it waits.
    await hub.react(friend, (await hub.page(friend)).messages.first, '❤️');
    expect(await reactions(), [
      (emoji: '👍', mine: true),
      (emoji: '🎉', mine: true),
    ]);
    expect(await waiting(), ['reaction:👍', 'reaction:🎉']);

    // Once the peer was told, taking it back is sent.
    final id = (await hub.page(friend)).messages.first.id;
    for (final control in await hub.store.controls(friend)) {
      await hub.store.removeControl(friend, control.id);
    }
    await hub.react(friend, (await hub.page(friend)).messages.first, '👍');
    expect(await waiting(), ['unreact:👍']);

    // The peer's reactions come and go the same way, apart from this user's.
    await hub.store.react(friend, id, '🎉', mine: false);
    expect(await reactions(), [
      (emoji: '🎉', mine: true),
      (emoji: '🎉', mine: false),
    ]);
    expect(await hub.store.unreact(friend, id, '🎉', mine: false), isTrue);
    expect(await hub.store.unreact(friend, id, '🎉', mine: false), isFalse);
    expect(await reactions(), [(emoji: '🎉', mine: true)]);
  }, skip: !Platform.isWindows);
}

class _TestProfile extends PreviewProfile {
  const _TestProfile(this.folder);

  final Directory folder;

  @override
  Future<Directory> directory() async => folder;
}
