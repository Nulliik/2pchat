import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:twopchat_preview/peer/history_cipher.dart';
import 'package:twopchat_preview/peer/peer_message_store.dart';
import 'package:twopchat_preview/profile/preview_profile.dart';

void main() {
  late PeerMessageStore store;
  final peer = base64Encode(List.filled(32, 2));

  setUp(() async {
    final directory = await Directory.systemTemp.createTemp('2pchat-unread-');
    addTearDown(() => directory.delete(recursive: true));
    store = await PeerMessageStore.open(
      _TestProfile(directory),
      cipher: const _PlainCipher(),
    );
    addTearDown(store.close);
    await store.bindIdentity(base64Encode(List.filled(32, 1)));
  });

  Future<int> unread() async => (await store.threads()).single.unread;

  test('a sealed one-time message is not unread once it was seen', () async {
    await store.receive(peer, 'once', 'private', oneTime: true);
    expect(await unread(), 1);

    expect(await store.readAll(peer), isTrue);
    expect(await unread(), 0);
    expect(await store.readAll(peer), isFalse);
    // The author hears of it only when it is opened.
    expect(await store.controls(peer), isEmpty);
    expect((await store.message(peer, 'once', outgoing: false))!.read, isFalse);

    await store.openOneTimeText(peer, 'once');
    expect(await store.controls(peer), hasLength(1));
    expect((await store.message(peer, 'once', outgoing: false))!.read, isTrue);
  });

  test('a later message counts alone after the chat was seen', () async {
    await store.receive(peer, 'once', 'private', oneTime: true);
    await store.receive(peer, 'first', 'hello');
    await store.readAll(peer);
    expect(await store.controls(peer), hasLength(1));
    await store.receive(peer, 'second', 'again');
    expect(await unread(), 1);
  });
}

class _PlainCipher extends HistoryCipher {
  const _PlainCipher();

  @override
  Future<Uint8List> seal(
    String scope,
    String text, {
    required bool create,
  }) async => utf8.encode(text);

  @override
  Future<String> open(String scope, Uint8List cipher) async =>
      utf8.decode(cipher);
}

class _TestProfile extends PreviewProfile {
  const _TestProfile(this.folder);

  final Directory folder;

  @override
  Future<Directory> directory() async => folder;
}
