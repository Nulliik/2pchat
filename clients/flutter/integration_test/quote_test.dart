import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:twopchat_preview/messenger/messenger_hub.dart';
import 'package:twopchat_preview/profile/preview_profile.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('a reply finds the message it quotes', (_) async {
    final directory = await Directory.systemTemp.createTemp('2pchat-quote-');
    final hub = await MessengerHub.open(_TestProfile(directory));
    addTearDown(() async {
      await hub.close();
      await directory.delete(recursive: true);
    });
    final friend = base64Encode(List.filled(32, 3));
    await hub.saveContact(friend, 'Friend');
    await hub.send(friend, 'first');
    final first = (await hub.page(friend)).messages.first;
    await hub.send(friend, 'second', reply: (id: first.id, text: 'first'));
    final reply = (await hub.page(friend)).messages.first;
    expect(reply.reply?.id, first.id);
    expect((await hub.quoted(friend, reply))?.text, 'first');
    // A deleted original is gone, and a message without a quote has none.
    await hub.deleteMessage(friend, first);
    expect(await hub.quoted(friend, reply), isNull);
    expect(await hub.quoted(friend, first), isNull);
  }, skip: !Platform.isWindows);
}

class _TestProfile extends PreviewProfile {
  const _TestProfile(this.folder);

  final Directory folder;

  @override
  Future<Directory> directory() async => folder;
}
