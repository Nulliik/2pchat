import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:twopchat_preview/engine/engine_service.dart';
import 'package:twopchat_preview/l10n/app_localizations.dart';
import 'package:twopchat_preview/media/media_controller.dart';
import 'package:twopchat_preview/media/media_files.dart';
import 'package:twopchat_preview/media/video_page.dart';
import 'package:twopchat_preview/media/video_transcoder.dart';
import 'package:twopchat_preview/media/voice.dart';
import 'package:twopchat_preview/messenger/hub_search.dart';
import 'package:twopchat_preview/messenger/messenger_hub.dart';
import 'package:twopchat_preview/network/network_page.dart';
import 'package:twopchat_preview/network/network_settings.dart';
import 'package:twopchat_preview/network/socks.dart';
import 'package:twopchat_preview/peer/native_peer_api.dart';
import 'package:twopchat_preview/peer/peer_routes.dart';
import 'package:twopchat_preview/profile/preview_profile.dart';

import 'sample_media.dart';

Future<void> eventually(Future<bool> Function() check) async {
  final deadline = DateTime.now().add(const Duration(seconds: 15));
  while (!await check()) {
    if (DateTime.now().isAfter(deadline)) fail('condition not reached');
    await Future<void>.delayed(const Duration(milliseconds: 50));
  }
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('sealed sounds and videos play without a clear copy', (
    tester,
  ) async {
    final directory = await Directory.systemTemp.createTemp('2pchat-media-');
    final hub = await MessengerHub.open(_TestProfile(directory));
    addTearDown(() async {
      await hub.close();
      await directory.delete(recursive: true);
    });
    final engine = hub.engine;
    final me = hub.fingerprint;

    // Loudness: the tone grows.
    final voice = await engine.prepareData(
      base64Decode(sampleVoice),
      'voice_1.m4a',
      'a' * 32,
    );
    final levels = (await hub.voice.levels(me, voice, outgoing: true))!;
    expect(levels.length.inMilliseconds, inInclusiveRange(1100, 1400));
    final bars = voiceBars(levels.levels, 10);
    expect(bars.first, lessThan(bars[5]));
    expect(bars[7], greaterThan(.8));

    // Plays to the end, reports it, and lets the file go.
    final heard = <String>[];
    hub.voice.onHeard = heard.add;
    await hub.voice.nextSpeed();
    expect(hub.voice.speed, 1.5);
    await hub.voice.toggle(me, voice, outgoing: true);
    expect(hub.voice.isPlaying(voice), isTrue);
    await eventually(
      () async => (hub.voice.position(voice) ?? Duration.zero) > Duration.zero,
    );
    await hub.voice.toggle(me, voice, outgoing: true);
    expect(hub.voice.isPlaying(voice), isFalse);
    expect(hub.voice.isCurrent(voice), isTrue);
    await hub.voice.seek(voice, .5);
    await hub.voice.toggle(me, voice, outgoing: true);
    await eventually(() async => heard.isNotEmpty);
    expect(heard, [voice]);
    expect(hub.voice.isCurrent(voice), isFalse);

    // Stopping everything, as the lock does, pauses it.
    await hub.voice.toggle(me, voice, outgoing: true);
    ActiveMedia.stopAll();
    await eventually(() async => !hub.voice.isPlaying(voice));
    await hub.voice.stop();

    // A video: the first picture is upright, and frames reach the texture.
    final video = await engine.prepareData(
      base64Decode(sampleVideo),
      'a.mp4',
      'b' * 32,
    );
    final poster = (await hub.posters.of(me, video, outgoing: true))!;
    expect((poster.image.width, poster.image.height), (64, 96));
    expect(poster.length.inMilliseconds, inInclusiveRange(900, 1100));
    final pixels = (await poster.image.toByteData(
      format: ui.ImageByteFormat.rawRgba,
    ))!;
    expect(pixels.getUint8((5 * 64 + 32) * 4 + 2), greaterThan(200));
    final handle = await engine.openMedia(me, video, outgoing: true);
    final player = await MediaController.open(handle: handle, video: true);
    expect(player.texture, isNotNull);
    expect(player.duration.inMilliseconds, inInclusiveRange(900, 1100));
    expect(player.width, greaterThan(0));
    await player.play();
    await eventually(() async => player.ended);
    expect(player.playing, isFalse);
    player.dispose();
    await engine.closeMedia(handle);

    // A closed file, a text and a stranger's handle do not play.
    await expectLater(
      MediaController.open(handle: handle),
      throwsA(isA<MediaFailure>()),
    );
    final text = await engine.prepareData(
      utf8.encode('no sound' * 100),
      'voice_2.m4a',
      'c' * 32,
    );
    expect(await hub.voice.levels(me, text, outgoing: true), isNull);
    await expectLater(
      hub.voice.toggle(me, text, outgoing: true),
      throwsA(isA<MediaFailure>()),
    );
    expect(await hub.posters.of(me, text, outgoing: true), isNull);

    await hub.close();
    for (final entry in directory.listSync(recursive: true)) {
      if (entry is! File) continue;
      final stored = latin1.decode(await entry.readAsBytes());
      for (final clear in ['ftypM4A', 'ftypisom', 'moov']) {
        expect(stored.contains(clear), isFalse, reason: entry.path);
      }
    }
  }, skip: !Platform.isWindows);

  testWidgets('a video is cut and encoded in memory', (tester) async {
    final directory = await Directory.systemTemp.createTemp('2pchat-cut-');
    final outside = await Directory.systemTemp.createTemp('2pchat-chosen-');
    final hub = await MessengerHub.open(_TestProfile(directory));
    addTearDown(() async {
      await hub.close();
      await directory.delete(recursive: true);
      await outside.delete(recursive: true);
    });
    final source = File('${outside.path}/a.mp4');
    await source.writeAsBytes(base64Decode(sampleVideo));
    final friend = base64Encode(List.filled(32, 3));
    await hub.saveContact(friend, 'Friend');

    final transcoder = VideoTranscoder(discard: hub.engine.closeMedia);
    const plan = (encode: true, side: 0, rate: 300000, size: 0);
    const from = Duration(milliseconds: 300);
    const to = Duration(milliseconds: 800);
    final seen = <double?>[];
    transcoder.progress.addListener(() => seen.add(transcoder.progress.value));
    final draft = (await transcoder.run(
      path: source.path,
      from: from,
      to: to,
      plan: plan,
    ))!;
    expect(seen.first, 0);
    expect(seen.last, isNull);
    await hub.sendDraft(friend, draft, 'a.mp4', caption: 'part');
    final file = (await hub.page(friend)).messages.single.file!;
    expect(file.name, 'a.mp4');
    final poster = (await hub.posters.of(friend, file.meta, outgoing: true))!;
    expect((poster.image.width, poster.image.height), (64, 96));
    expect(poster.length.inMilliseconds, inInclusiveRange(350, 650));
    final pixels = (await poster.image.toByteData(
      format: ui.ImageByteFormat.rawRgba,
    ))!;
    expect(pixels.getUint8((5 * 64 + 32) * 4 + 2), greaterThan(150));

    // The draft is gone, a cancelled one never comes, and a text fails.
    await expectLater(
      hub.engine.prepareDraft(draft, 'b.mp4', 'b' * 32),
      throwsA(isA<EngineFailure>()),
    );
    final cancelled = transcoder.run(
      path: source.path,
      from: from,
      to: to,
      plan: plan,
    );
    await Future<void>.delayed(const Duration(milliseconds: 20));
    await transcoder.cancel();
    expect(await cancelled, isNull);
    final text = File('${outside.path}/b.mp4');
    await text.writeAsString('no video' * 100);
    await expectLater(
      transcoder.run(path: text.path, from: from, to: to, plan: plan),
      throwsA(isA<MediaFailure>()),
    );

    await hub.close();
    for (final entry in directory.listSync(recursive: true)) {
      if (entry is! File) continue;
      final stored = latin1.decode(await entry.readAsBytes());
      for (final clear in ['ftyp', 'moov', 'mdat']) {
        expect(stored.contains(clear), isFalse, reason: entry.path);
      }
    }
    expect(outside.listSync().length, 2);
  }, skip: !Platform.isWindows);

  testWidgets('a recording is sealed, or the missing microphone is told', (
    _,
  ) async {
    final directory = await Directory.systemTemp.createTemp('2pchat-record-');
    final hub = await MessengerHub.open(_TestProfile(directory));
    addTearDown(() async {
      await hub.close();
      await directory.delete(recursive: true);
    });
    final recorder = VoiceRecorder();
    try {
      await recorder.start();
    } on MicrophoneDenied {
      markTestSkipped('no microphone');
      return;
    }
    await eventually(
      () async => recorder.length > const Duration(milliseconds: 1500),
    );
    expect(recorder.recent, isNotEmpty);
    final draft = (await recorder.stop(hub.engine, 'a' * 32))!;
    expect(draft.levels.length.inMilliseconds, greaterThan(1400));
    final decoded = await hub.voice.levels(
      hub.fingerprint,
      draft.meta,
      outgoing: true,
    );
    expect(
      decoded!.length.inMilliseconds,
      closeTo(draft.levels.length.inMilliseconds, 150),
    );
    final friend = base64Encode(List.filled(32, 3));
    await hub.saveContact(friend, 'Friend');
    await hub.sendVoice(friend, draft);
    final file = (await hub.page(friend)).messages.single.file!;
    expect(isVoice(file.name, file.size), isTrue);
    expect(isUnaskedOffer(file.meta), isTrue);

    // A moment is not a message, and a cancelled one leaves nothing.
    await recorder.start();
    expect(await recorder.stop(hub.engine, 'b' * 32), isNull);
    await recorder.start();
    await recorder.cancel();
    expect(recorder.recording, isFalse);
    recorder.dispose();
  }, skip: !Platform.isWindows);

  testWidgets('network choices are sealed and used', (tester) async {
    final directory = await Directory.systemTemp.createTemp('2pchat-network-');
    final profile = _TestProfile(directory);
    // An earlier version used one node and no public ones.
    const old = 'tls://old.example:443';
    await File('${directory.path}/engine-routes.json').writeAsString(
      jsonEncode({
        'yggdrasil': {'meshPeer': old},
      }),
    );
    var hub = await MessengerHub.open(profile);
    addTearDown(() async {
      await hub.close();
      await directory.delete(recursive: true);
    });
    expect(hub.network.usesPublicPeers, isFalse);
    expect(hub.network.meshPeers, [old]);
    await eventually(() async => hub.routeStatus(PeerRoute.yggdrasil) != null);

    expect(await hub.network.addPeer('http://x:1'), isFalse);
    expect(await hub.network.addPeer(' tcp://127.0.0.1:9 '), isTrue);
    expect(hub.meshPeersChanged, isTrue);
    await hub.network.setPeerEnabled(old, false);
    expect(hub.network.meshPeers, ['tcp://127.0.0.1:9']);
    await hub.network.checkPeers();
    expect(hub.network.delay('tcp://127.0.0.1:9'), isNull);
    expect(hub.network.checked('tcp://127.0.0.1:9'), isTrue);
    final address = hub.routeStatus(PeerRoute.yggdrasil)?.endpoint;
    await hub.applyMeshPeers();
    expect(hub.meshPeersChanged, isFalse);
    await eventually(
      () async => hub.routeStatus(PeerRoute.yggdrasil)?.ready ?? false,
    );
    if (address != null) {
      expect(hub.routeStatus(PeerRoute.yggdrasil)!.endpoint, address);
    }
    // It runs, but is connected to no node.
    await eventually(
      () async => hub.routeStatus(PeerRoute.yggdrasil)?.links == 0,
    );
    await hub.stopRoute(PeerRoute.yggdrasil);

    const tracker = 'https://my.example/announce';
    final first = hub.network.trackers(PeerRoute.direct).first;
    expect(await hub.network.addTracker(tracker), isTrue);
    await hub.network.setTrackerEnabled(first, false);
    await hub.network.setDhtBootstrap('192.0.2.1:6881');
    final chosen = hub.network.trackers(PeerRoute.direct);
    expect(chosen.first, tracker);
    expect(chosen.contains(first), isFalse);

    // A proxy carries no UDP, and is asked for names.
    final relay = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(relay.close);
    final asked = <String>[];
    relay.listen((socket) {
      var greeted = false;
      socket.listen((data) {
        if (greeted) asked.add(latin1.decode(data));
        socket.add(greeted ? [5, 0, 0, 1, 0, 0, 0, 0, 0, 0] : [5, 0]);
        greeted = true;
      }, onError: (Object _) {});
    });
    final proxy = '127.0.0.1:${relay.port}';
    expect(await hub.setProxy('nowhere', on: true), isFalse);
    expect(await hub.setProxy(proxy, on: true), isTrue);
    expect(
      hub.network.trackers(PeerRoute.direct).any((url) => url.startsWith('udp')),
      isFalse,
    );
    expect(hub.network.dht, isFalse);
    await askProxy(proxy);
    await askProxy(proxy, host: 'node.invalid', port: 5);
    expect(asked.single, contains('node.invalid'));
    await expectLater(
      hub.engine.findTrackers(
        PeerRoute.direct,
        ['udp://tracker.invalid:80'],
        'n',
        'c',
        local: '',
        udpRelay: '',
        searchId: 1,
      ),
      throwsA(isA<EngineFailure>()),
    );
    await hub.setProxy(proxy, on: false);
    expect(hub.network.trackers(PeerRoute.direct), chosen);

    // A command that waits holds up no other, and a search stops at once.
    final silent = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(silent.close);
    final waiting = <Socket>[];
    silent.listen((socket) {
      waiting.add(socket);
      socket.listen((_) {}, onError: (Object _) {});
    });
    final search = expectLater(
      hub.engine.findTrackers(
        PeerRoute.direct,
        ['http://127.0.0.1:${silent.port}/announce'],
        'name',
        'code',
        local: '',
        udpRelay: '',
        searchId: 2,
      ),
      throwsA(isA<EngineFailure>()),
    );
    final dial = expectLater(
      hub.engine.connect(
        base64Encode(List.filled(32, 9)),
        PeerRoute.direct,
        '127.0.0.1:${silent.port}',
      ),
      throwsA(isA<EngineFailure>()),
    );
    await eventually(() async => waiting.length == 2);
    final clock = Stopwatch()..start();
    await hub.engine.traffic();
    await hub.engine.stopFind(PeerRoute.direct, 2);
    await search;
    expect(clock.elapsedMilliseconds, lessThan(1000));
    for (final socket in waiting) {
      socket.destroy();
    }
    await dial;

    await hub.setAddressPolicy(AddressPolicy.never);
    expect(hub.hidesAddress, isTrue);
    await expectLater(
      HubBitTorrentSearch(hub, PeerRoute.direct).findTrackers(chosen, 'n', 'c'),
      throwsA(
        isA<PeerFailure>().having((f) => f.code, 'code', 'addressHidden'),
      ),
    );
    await hub.setAddressPolicy(AddressPolicy.auto);
    expect(hub.hidesAddress, isFalse);

    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: const [
          AppLocalizations.delegate,
          ...GlobalMaterialLocalizations.delegates,
        ],
        locale: const ui.Locale('en'),
        supportedLocales: AppLocalizations.supportedLocales,
        home: YggdrasilSettingsPage(hub: hub),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('network-yggdrasil')), findsOneWidget);
    await tester.ensureVisible(find.byKey(const ValueKey('network-peers')));
    await tester.tap(find.byKey(const ValueKey('network-peers')));
    await tester.pumpAndSettle();
    expect(find.text('127.0.0.1:9'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());

    await hub.close();
    for (final name in ['network-settings', 'engine-routes.json']) {
      final stored = await File('${directory.path}/$name').readAsString();
      expect(stored.contains('example'), isFalse, reason: name);
    }
    hub = await MessengerHub.open(profile);
    expect(hub.network.trackers(PeerRoute.direct), chosen);
    expect(hub.network.peerEnabled(old), isFalse);
    expect(hub.network.dhtBootstrap, '192.0.2.1:6881');
    expect(hub.network.proxyAddress, proxy);
    expect(hub.network.proxy, isEmpty);
    expect(hub.network.addressPolicy, AddressPolicy.auto);
    await hub.resetNetwork();
    expect(hub.network.proxyAddress, isEmpty);
    expect(hub.network.addressPolicy, AddressPolicy.always);
    expect(hub.network.customPeers, isEmpty);
    expect(hub.network.trackers(PeerRoute.direct).first, first);
  }, skip: !Platform.isWindows);

  testWidgets('the video page shows what cannot be played', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: const [
          AppLocalizations.delegate,
          ...GlobalMaterialLocalizations.delegates,
        ],
        locale: const ui.Locale('en'),
        supportedLocales: AppLocalizations.supportedLocales,
        home: VideoPage(
          title: 'x.mp4',
          open: () async => throw const MediaFailure(),
        ),
      ),
    );
    await tester.pump();
    await tester.pump();
    final strings = await AppLocalizations.delegate.load(const ui.Locale('en'));
    expect(find.text(strings.mediaError), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

}

class _TestProfile extends PreviewProfile {
  const _TestProfile(this.folder);

  final Directory folder;

  @override
  Future<Directory> directory() async => folder;
}
