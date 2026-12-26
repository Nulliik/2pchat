import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as path;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:twopchat_preview/media/media_controller.dart';
import 'package:twopchat_preview/media/media_files.dart';
import 'package:twopchat_preview/media/video_transcoder.dart';
import 'package:twopchat_preview/media/voice.dart';
import 'package:twopchat_preview/messenger/messenger_hub.dart';
import 'package:twopchat_preview/network/local_addresses.dart';
import 'package:twopchat_preview/network/network_settings.dart';
import 'package:twopchat_preview/network/socks.dart';
import 'package:twopchat_preview/peer/history_cipher.dart';
import 'package:twopchat_preview/peer/peer_routes.dart';
import 'package:twopchat_preview/peer/tracker_catalog.dart';
import 'package:twopchat_preview/profile/contact_book.dart';
import 'package:twopchat_preview/profile/preview_profile.dart';
import 'package:twopchat_preview/profile/profile_database.dart';

void main() {
  test('only nodes the routes accept are accepted', () {
    for (final good in [
      'tls://example.org:443',
      'tcp://192.0.2.1:1',
      'tls://[2001:db8::1]:65535',
      'tls://a.example:1?key=${'0' * 64}',
      ...publicMeshPeers,
    ]) {
      expect(parseMeshPeer(good), isNotNull, reason: good);
    }
    for (final bad in [
      '',
      'example.org:443',
      'http://example.org:443',
      'tls://example.org',
      'tls://example.org:0',
      'tls://example.org:70000',
      'tls://user@example.org:443',
      'tls://example.org:443/',
      'tls://example.org:443#x',
      'tls://example.org:443?key=1',
      'tls://example.org:443?key=${'0' * 64}&x=1',
      'tls://a:1,tls://b:2',
      'tls://${'a' * 320}:1',
    ]) {
      expect(parseMeshPeer(bad), isNull, reason: bad);
    }
    expect(publicMeshPeers.toSet(), hasLength(publicMeshPeers.length));
  });

  test(
    'the routes of this version are not taken for those of an earlier one',
    () {
      // Otherwise the public nodes are off after the first restart.
      expect(MessengerHub.meshPeerBefore('{"yggdrasil":{},"tor":{}}'), isNull);
      expect(MessengerHub.meshPeerBefore('{"tor":{}}'), isNull);
      expect(MessengerHub.meshPeerBefore('{"yggdrasil":{"meshPeer":""}}'), '');
      expect(
        MessengerHub.meshPeerBefore('{"yggdrasil":{"meshPeer":"tcp://a.b:1"}}'),
        'tcp://a.b:1',
      );
    },
  );

  test('a mode allows no more than its name says', () {
    expect(NetworkMode.any.routes, PeerRoute.values);
    expect(NetworkMode.overlays.routes, [PeerRoute.yggdrasil, PeerRoute.tor]);
    expect(NetworkMode.mesh.routes, [PeerRoute.yggdrasil]);
    expect(NetworkMode.tor.routes, [PeerRoute.tor]);
  });

  test('a contact keeps its route through changes and an upgrade', () async {
    final folder = await Directory.systemTemp.createTemp('2pchat-book-');
    addTearDown(() => folder.delete(recursive: true));
    final peer = base64Encode(List.filled(32, 7));
    final other = base64Encode(List.filled(32, 8));
    sqfliteFfiInit();
    final old = await databaseFactoryFfi.openDatabase(
      path.join(folder.path, 'peer_contacts.sqlite3'),
      options: OpenDatabaseOptions(
        version: 2,
        onCreate: (db, _) => db.execute(
          'CREATE TABLE contact (fingerprint TEXT PRIMARY KEY NOT NULL, '
          "name TEXT NOT NULL, route TEXT NOT NULL DEFAULT 'direct', "
          "endpoints TEXT NOT NULL DEFAULT '[]')",
        ),
      ),
    );
    await old.insert('contact', {
      'fingerprint': peer,
      'name': 'A longer name',
      'endpoints': '["8.8.4.4:5001"]',
    });
    await old.insert('contact', {'fingerprint': other, 'name': 'Removed'});
    await old.delete('contact', where: 'fingerprint = ?', whereArgs: [other]);
    await old.close();
    final book = ContactBook(_Profile(folder), cipher: const _Cipher());
    final first = (await book.records()).single;
    expect((first.name, first.route), ('A longer name', 'direct'));
    expect(first.endpoints, ['8.8.4.4:5001']);
    // The file does not say who they are, also not where something was erased.
    Future<void> sealed() async {
      final bytes = latin1.decode(
        await File(path.join(folder.path, 'peer_contacts.sqlite3'))
            .readAsBytes(),
      );
      for (final text in [
        peer,
        other,
        'A longer',
        'Removed',
        '8.8.4.4',
        '1.2.3',
      ]) {
        expect(bytes.contains(text), isFalse, reason: text);
      }
    }

    await sealed();
    Future<String> only(String peer) async => (await book.records())
        .singleWhere((record) => record.fingerprint == peer)
        .only;
    expect(await only(peer), '');
    await book.saveOnly(peer, 'tor');
    await book.saveRecord(other, 'B');
    expect((await only(peer), await only(other)), ('tor', ''));
    await book.saveRecord(peer, 'C', route: 'direct', endpoints: ['1.2.3.4:5']);
    await book.saveEndpoints(peer, 'direct', ['1.2.3.4:6']);
    expect(await only(peer), 'tor');
    await sealed();
    await book.saveOnly(base64Encode(List.filled(32, 9)), 'tor');
    expect(await book.records(), hasLength(2));
    // Rather nothing than a list without someone.
    final db = await openProfileDatabase(
      path.join(folder.path, 'peer_contacts.sqlite3'),
      const _Cipher(),
    );
    await db.insert('sealed_contact', {'id': 'x', 'sealed': Uint8List(40)});
    await db.close();
    await expectLater(book.records(), throwsA(anything));
    await expectLater(book.saveOnly(peer, ''), throwsA(anything));
    final again = await openProfileDatabase(
      path.join(folder.path, 'peer_contacts.sqlite3'),
      const _Cipher(),
    );
    await again.delete('sealed_contact', where: "id = 'x'");
    await again.close();
    expect(await only(peer), 'tor');
    await book.remove(peer);
    await book.saveRecord(peer, 'D');
    expect(await only(peer), '');
  });

  test('trackers are checked and belong to a route', () {
    for (final route in trackerCatalog.keys) {
      for (final url in trackerCatalog[route]!) {
        expect(isTracker(url), isTrue, reason: url);
        expect(trackerRoute(url), route, reason: url);
      }
    }
    for (final bad in [
      '',
      'ftp://x/a',
      'udp://x/announce',
      'https://u:p@x/announce',
      'https://x/a#b',
      'https://${'x' * 600}/a',
    ]) {
      expect(isTracker(bad), isFalse, reason: bad);
    }
    expect(trackerRoute('http://[2001:db8::1]/announce'), PeerRoute.direct);
    expect(trackerRoute('http://[3ff::1]/announce'), PeerRoute.yggdrasil);
  });

  test('voice messages are recognized by name and size', () {
    expect(isVoice('voice_1764480000000.m4a', 100), isTrue);
    for (final (name, size) in [
      ('voice_1.m4a', 6 << 20),
      ('voice_.m4a', 1),
      ('voice_1.exe', 1),
      ('my voice_1.m4a', 1),
      ('song.m4a', 1),
    ]) {
      expect(isVoice(name, size), isFalse, reason: name);
    }
    expect(isAudioName('a.MP3'), isTrue);
    expect(isVideoName('a.Mp4'), isTrue);
    expect(isVideoName('a.mp4.exe'), isFalse);
  });

  test('bars follow the loudness', () {
    final levels = Uint8List.fromList([0, 0, 50, 200, 200, 50, 0, 0]);
    final bars = voiceBars(levels, 4);
    expect(bars, [0, 1, 1, 0]);
    expect(voiceBars(levels, 16), hasLength(16));
    expect(voiceBars(Uint8List(0), 3), [0, 0, 0]);
    // Silence is not blown up to a voice.
    expect(voiceBars(Uint8List.fromList([1, 1]), 2).first, lessThan(.3));
    expect(clockText(const Duration(seconds: 65)), '1:05');
    expect(clockText(const Duration(hours: 1, seconds: 3)), '1:00:03');
  });

  test('a proxy is a host and a port', () {
    for (final good in [
      '127.0.0.1:1080',
      'proxy.example:9050',
      'localhost:1',
      '[2001:db8::1]:1080',
    ]) {
      expect(parseProxy(good), isNotNull, reason: good);
    }
    for (final bad in [
      '',
      ':1',
      '127.0.0.1',
      '127.0.0.1:0',
      '127.0.0.1:070',
      '127.0.0.1:65536',
      '0.0.0.0:1',
      '1.2.3:4',
      'user@host:1',
      'ho st:1',
      '-a:1',
      '2001:db8::1:1080',
      '[::]:1',
      '[fe80::1%eth0]:1',
      'socks5://a:1',
    ]) {
      expect(parseProxy(bad), isNull, reason: bad);
    }
  });

  test('a video is compressed only if that helps', () {
    const second = Duration(seconds: 1);
    final clip = VideoSource(
      width: 1080,
      height: 1920,
      length: second * 60,
      size: 60 * 1000 * 1000,
    );
    expect(clip.choices(second * 60), VideoQuality.values);
    expect(clip.plan(VideoQuality.original, second * 60)!.encode, isFalse);
    final small = clip.plan(VideoQuality.medium, second * 30)!;
    expect((small.encode, small.side, small.rate), (true, 720, 2500000));
    expect(small.size, closeTo(30 * 2628000 / 8, 10));
    // A part of the original is encoded at its own rate.
    final part = clip.plan(VideoQuality.original, second * 30)!;
    expect((part.encode, part.side), (true, 0));
    expect(part.rate, lessThanOrEqualTo(8000000));
    // Nothing is made larger or wider.
    final tiny = VideoSource(
      width: 320,
      height: 240,
      length: second * 10,
      size: 200000,
    );
    expect(tiny.choices(second * 10), [VideoQuality.original]);
    // What is too large for both clients is made to fit, or refused.
    final film = VideoSource(
      width: 1920,
      height: 1080,
      length: second * 1200,
      size: 900 * 1000 * 1000,
    );
    for (final quality in film.choices(second * 1200)) {
      final plan = film.plan(quality, second * 1200)!;
      expect(plan.encode, isTrue);
      expect(plan.size, lessThan(maxSentFile));
    }
    expect(film.choices(second * 1200), isNotEmpty);
    expect(
      VideoSource(
        width: 1920,
        height: 1080,
        length: second * 20000,
        size: 900 * 1000 * 1000,
      ).choices(second * 20000),
      isEmpty,
    );
  });

  test('only addresses others may reach are told', () {
    bool told(String name, String address) =>
        isReachable(name, InternetAddress(address));
    for (final (name, address) in [
      ('Ethernet', '192.168.1.5'),
      ('wlan0', '10.0.2.16'),
      ('Radmin VPN', '26.1.2.3'),
      ('Wi-Fi', '2001:db8::5'),
      ('rmnet_data0', '2a00:1::5'),
    ]) {
      expect(told(name, address), isTrue, reason: '$name $address');
    }
    for (final (name, address) in [
      ('vEthernet (WSL)', '172.20.0.1'),
      ('VirtualBox Host-Only Network', '192.168.56.1'),
      ('docker0', '172.17.0.1'),
      ('tun0', '10.8.0.2'),
      ('rmnet_data0', '10.20.30.40'),
      ('Ethernet', '169.254.1.1'),
      ('Ethernet', '127.0.0.1'),
      ('Wi-Fi', 'fe80::1'),
      ('Wi-Fi', 'fd00::1'),
      ('tun0', '2001:db8::5'),
      ('Ethernet', '200:1::1'),
    ]) {
      expect(told(name, address), isFalse, reason: '$name $address');
    }
    expect(joinAddress('192.0.2.1', 5), '192.0.2.1:5');
    expect(joinAddress('2001:db8::1', 5), '[2001:db8::1]:5');
  });
}

/// Stands for DPAPI and Keystore, which tests without an engine do not have.
class _Cipher implements HistoryCipher {
  const _Cipher();

  static List<int> _mix(String scope, List<int> bytes) => [
    for (final (i, byte) in bytes.indexed)
      byte ^ 0xa5 ^ scope.codeUnitAt(i % scope.length),
  ];

  @override
  Future<Uint8List> seal(
    String scope,
    String text, {
    required bool create,
  }) async => Uint8List.fromList(_mix(scope, utf8.encode(text)));

  @override
  Future<String> open(String scope, Uint8List cipher) async =>
      utf8.decode(_mix(scope, cipher));
}

class _Profile extends PreviewProfile {
  const _Profile(this.folder);

  final Directory folder;

  @override
  Future<Directory> directory() async => folder;
}
