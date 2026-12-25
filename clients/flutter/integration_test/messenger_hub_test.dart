import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as path;
import 'package:twopchat_preview/chat/sqlite_chat_store.dart';
import 'package:twopchat_preview/engine/engine_service.dart';
import 'package:twopchat_preview/l10n/app_localizations.dart';
import 'package:twopchat_preview/main.dart';
import 'package:twopchat_preview/onboarding/onboarding_page.dart';
import 'package:twopchat_preview/messenger/contact_menu.dart';
import 'package:twopchat_preview/messenger/messenger_hub.dart';
import 'package:twopchat_preview/messenger/route_keys.dart';
import 'package:twopchat_preview/messenger/settings_page.dart';
import 'package:twopchat_preview/network/network_settings.dart';
import 'package:twopchat_preview/network/traffic.dart';
import 'package:twopchat_preview/network/traffic_page.dart';
import 'package:twopchat_preview/peer/native_peer_api.dart';
import 'package:twopchat_preview/peer/peer_attachment.dart';
import 'package:twopchat_preview/peer/peer_routes.dart';
import 'package:twopchat_preview/profile/erase_profile.dart';
import 'package:twopchat_preview/profile/preview_profile.dart';
import 'package:twopchat_preview/profile/user_profile.dart';

import 'complete_profile.dart';

Future<void> eventually(
  Future<bool> Function() check, {
  Duration timeout = const Duration(seconds: 10),
}) async {
  final deadline = DateTime.now().add(timeout);
  while (!await check()) {
    if (DateTime.now().isAfter(deadline)) fail('condition not reached');
    await Future<void>.delayed(const Duration(milliseconds: 50));
  }
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'hub stores, receipts and delivers through the engine',
    (tester) async {
      final directory = await Directory.systemTemp.createTemp('2pchat-hub-');
      final hub = await MessengerHub.open(_TestProfile(directory));
      addTearDown(() async {
        await hub.close();
        await directory.delete(recursive: true);
      });
      final port = hub.directPort!;

      final node = await callPreview({'command': 'open', 'route': 'direct'});
      final token = node['token'];
      final friend = node['fingerprint'] as String;
      addTearDown(() => callPreview({'command': 'close', 'token': token}));
      await callPreview({'command': 'pin', 'token': token, 'peer': hub.fingerprint});
      await hub.engine.allowPairing(friend);
      await callPreview({
        'command': 'dial',
        'token': token,
        'endpoint': '127.0.0.1:$port',
        'proxy': '',
      });
      await eventually(
        () async => hub.engine.peer(friend)?.presence == PeerPresence.online,
      );

      await hub.saveContact(friend, 'Friend');
      expect(hub.thread(friend)?.title, 'Friend');
      expect(hub.thread(friend)?.presence, PeerPresence.online);

      // Incoming: stored once, receipt after the commit.
      final incoming = 'e' * 32;
      await callPreview({
        'command': 'deliver',
        'token': token,
        'id': incoming,
        'text': 'hello hub',
      });
      final polled = <Map>[];
      Future<bool> nodeSaw(bool Function(Map frame) match) async {
        final status =
            (await callPreview({'command': 'poll', 'token': token}))['status']
                as Map;
        polled.addAll((status['delivery'] as List? ?? const []).cast<Map>());
        return polled.any(match);
      }

      await eventually(
        () => nodeSaw((f) => f['id'] == incoming && f['text'] == null),
      );
      final page = await hub.page(friend);
      expect(page.messages.where((m) => m.text == 'hello hub'), hasLength(1));

      // Outgoing: queued, sent while online, delivered by the friend's receipt.
      final sent = await hub.send(friend, 'hello node');
      await eventually(
        () => nodeSaw((f) => f['id'] == sent.id && f['text'] == 'hello node'),
      );
      await callPreview({
        'command': 'deliver',
        'token': token,
        'id': sent.id,
        'receipt': true,
      });

      // The traffic of both is counted, stored sealed, and shown.
      TrafficCount of(TrafficUsage usage, TrafficKind kind) =>
          usage.table(1)[(route: PeerRoute.direct, kind: kind)] ??
          const TrafficCount();
      await hub.traffic.refresh();
      final messages = of(hub.traffic, TrafficKind.messages);
      expect((messages.sentItems, messages.receivedItems), (1, 1));
      expect(messages.received, greaterThan('hello hub'.length));
      expect(of(hub.traffic, TrafficKind.service).sent, greaterThan(500));
      final counted = TrafficUsage.sumOf(hub.traffic.table(null).values).bytes;
      expect(hub.traffic.byDay(7).last.count.bytes, counted);
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: const [
            AppLocalizations.delegate,
            ...GlobalMaterialLocalizations.delegates,
          ],
          locale: const Locale('en'),
          supportedLocales: AppLocalizations.supportedLocales,
          home: TrafficPage(usage: hub.traffic),
        ),
      );
      await tester.pump();
      expect(find.byKey(const ValueKey('traffic-day')), findsOneWidget);
      expect(find.text('Messages'), findsOneWidget);
      await tester.tap(find.text('All'));
      await tester.pump();
      expect(find.byKey(const ValueKey('traffic-day')), findsNothing);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      await hub.traffic.close();
      final stored = await File('${directory.path}/traffic').readAsString();
      expect(stored.contains('direct'), isFalse);
      final again = TrafficUsage(hub.profile, hub.engine);
      await again.load();
      expect(
        TrafficUsage.sumOf(again.table(null).values).bytes,
        greaterThanOrEqualTo(counted),
      );
      await hub.traffic.reset();
      expect(hub.traffic.table(null), isEmpty);

      // Two files in a row: each needs consent and ends delivered.
      final errors = <String>[];
      hub.fileErrors.listen(errors.add);
      for (var round = 0; round < 2; round++) {
        final body = Uint8List.fromList(
          List.generate(100000, (i) => (i * 7 + round) & 0xff),
        );
        final files = hub.files(friend);
        await files.choose(
          pick: () async =>
              (name: 'f$round.bin', bytes: body.asUnmodifiableView()),
        );
        Future<Map?> seen() async =>
            ((await callPreview({'command': 'poll', 'token': token}))['status']
                    as Map)['incomingFile']
                as Map?;
        await eventually(() async => (await seen())?['name'] == 'f$round.bin');
        final id = (await seen())!['id'] as String;
        Future<Map<String, Object?>> act(
          String action, [
          int offset = 0,
        ]) => callPreview({
          'command': 'attachment',
          'token': token,
          'file': {'action': action, 'id': id, 'offset': offset},
        });
        await act('accept');
        await eventually(() async => (await seen())?['state'] == 'ready');
        await eventually(
          () async => files.outgoing?.phase == AttachmentPhase.done,
        );
        final got = <int>[];
        while (got.length < body.length) {
          got.addAll(
            base64Decode((await act('read', got.length))['data'] as String),
          );
        }
        expect(got, body);
        await act('discard');
        await files.discard(id);
        await eventually(() async => files.outgoing == null);
      }
      expect(errors, isEmpty);

      await eventually(() async {
        final messages = (await hub.page(friend)).messages;
        return messages.any((m) => m.id == sent.id && m.delivered);
      });
    },
    skip: !Platform.isWindows,
  );

  testWidgets(
    'route keys survive a restart sealed and change only on request',
    (_) async {
      final directory = await Directory.systemTemp.createTemp('2pchat-keys-');
      final profile = _TestProfile(directory);
      final hub = await MessengerHub.open(profile);
      addTearDown(() async {
        await hub.close();
        await directory.delete(recursive: true);
      });
      // A profile with a large picture survives sealed; other scopes differ.
      final shown = UserProfileStore(profile);
      final friend = base64Encode(List.filled(32, 3));
      final picture = Uint8List.fromList([
        0xff, 0xd8, 0xff, //
        for (var i = 0; i < 200000; i++) i & 0xff,
      ]);
      final mine = UserProfile(
        name: 'Имя 👋',
        about: 'secret about',
        avatar: picture,
      );
      await shown.save(friend, mine);
      final back = await shown.load(friend);
      expect((back.name, back.about), (mine.name, mine.about));
      expect(back.avatar, picture);
      expect((await shown.load(null)).isEmpty, isTrue);
      final stored = Directory('${directory.path}/profiles-shown').listSync();
      expect(
        latin1
            .decode(await File(stored.single.path).readAsBytes())
            .contains('secret'),
        isFalse,
      );
      await shown.save(friend, const UserProfile());
      expect((await shown.load(friend)).isEmpty, isTrue);

      // A forwarded file is a copy with its own metadata.
      final content = List.generate(70000, (i) => i * 11 & 0xff);
      final source = File('${directory.path}/source.bin');
      await source.writeAsBytes(content);
      final meta = await hub.engine.prepareFile(source.path, 'a.bin', 'a' * 32);
      final copy = await hub.engine.forwardFile(
        friend,
        meta,
        'a.bin',
        'b' * 32,
        outgoing: true,
      );
      expect(copy, isNot(meta));
      final result = File('${directory.path}/result.bin');
      await hub.engine.exportFile(friend, copy, result.path, outgoing: true);
      expect(await result.readAsBytes(), content);

      await hub.setMuted(friend, true);
      expect(hub.isMuted(friend), isTrue);
      expect(
        await File('${directory.path}/contact-choices.json').readAsString(),
        contains(friend),
      );

      final keys = RouteKeys(profile, hub.engine.routeKey);
      for (final route in [PeerRoute.yggdrasil, PeerRoute.tor]) {
        final first = await keys.load(route);
        final again = await RouteKeys(profile, hub.engine.routeKey).load(route);
        expect(again, first);
        final file = File('${directory.path}/route-key-${route.name}');
        final stored = latin1.decode(await file.readAsBytes());
        expect(stored.contains(first.seed), isFalse);
        expect(stored.contains(first.key), isFalse);

        await file.writeAsBytes([1, 2, 3]);
        await expectLater(keys.load(route), throwsA(isA<PeerFailure>()));
        await keys.forget(route);
        expect((await keys.load(route)).key, isNot(first.key));
      }
      final mesh = await keys.load(PeerRoute.yggdrasil);
      expect(hub.network.usesPublicPeers, isTrue);
      await hub.network.setPublicPeers(false); // tests contact nobody
      await hub.startRoute(PeerRoute.yggdrasil);
      final address = hub.routeStatus(PeerRoute.yggdrasil)?.endpoint;
      expect(address, isNotNull);
      await hub.stopRoute(PeerRoute.yggdrasil);
      await hub.startRoute(PeerRoute.yggdrasil);
      expect(hub.routeStatus(PeerRoute.yggdrasil)?.endpoint, address);
      await hub.renewAddress(PeerRoute.yggdrasil);
      expect(hub.routeStatus(PeerRoute.yggdrasil)?.endpoint, isNot(address));
      expect((await keys.load(PeerRoute.yggdrasil)).key, isNot(mesh.key));

      // Erasing leaves nothing but the named profiles and gives a new identity.
      final before = hub.fingerprint;
      await hub.close();
      final named = File('${directory.path}/profiles/profile-x/keep');
      await named.create(recursive: true);
      await eraseProfile(profile);
      expect(
        directory.listSync().map((entry) => path.basename(entry.path)),
        ['profiles'],
      );
      expect(named.existsSync(), isTrue);
      final fresh = await MessengerHub.open(profile);
      expect(fresh.fingerprint, isNot(before));
      expect(fresh.threads, isEmpty);
      await fresh.close();
    },
    skip: !Platform.isWindows,
  );

  testWidgets(
    'only the allowed routes run, for all and for one contact',
    (tester) async {
      final directory = await Directory.systemTemp.createTemp('2pchat-mode-');
      addTearDown(() => directory.delete(recursive: true));
      final profile = _TestProfile(directory);
      var hub = await MessengerHub.open(profile);
      final port = hub.directPort!;
      await hub.network.setPublicPeers(false); // tests contact nobody

      final node = await callPreview({'command': 'open', 'route': 'direct'});
      final token = node['token'];
      final friend = node['fingerprint'] as String;
      addTearDown(() => callPreview({'command': 'close', 'token': token}));
      await callPreview({'command': 'pin', 'token': token, 'peer': hub.fingerprint});
      Future<void> dial() async {
        try {
          await callPreview({
            'command': 'dial',
            'token': token,
            'endpoint': '127.0.0.1:$port',
            'proxy': '',
          });
        } on PeerFailure {
          // Refused.
        }
      }

      bool online() =>
          hub.engine.peer(friend)?.presence == PeerPresence.online;
      Future<void> staysAway() async {
        await eventually(() async => !online());
        await dial();
        await Future<void>.delayed(const Duration(seconds: 1));
        expect(online(), isFalse);
      }

      await hub.engine.allowPairing(friend);
      await dial();
      await eventually(() async => online());
      await hub.saveContact(friend, 'Friend');

      await hub.setContactOnly(friend, PeerRoute.tor);
      expect(hub.contactOnly(friend), PeerRoute.tor);
      expect(hub.missingRoute(friend), PeerRoute.tor);
      await staysAway();

      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('ru'),
          localizationsDelegates: const [
            AppLocalizations.delegate,
            ...GlobalMaterialLocalizations.delegates,
          ],
          supportedLocales: AppLocalizations.supportedLocales,
          home: Builder(
            builder: (context) => TextButton(
              onPressed: () => showContactRoute(context, hub, friend),
              child: const Text('open'),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      expect(find.textContaining('Tor: канал выключен'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('contact-route-auto')));
      await eventually(() async => hub.contactOnly(friend) == null);
      await tester.pumpWidget(const SizedBox());
      await eventually(() async {
        if (!online()) await dial();
        return online();
      });

      await hub.startRoute(PeerRoute.yggdrasil);
      await hub.setNetworkMode(NetworkMode.tor);
      expect(hub.directPort, isNull);
      expect(hub.hidesAddress, isTrue);
      expect(hub.routeStatus(PeerRoute.yggdrasil), isNull);
      await expectLater(
        hub.startRoute(PeerRoute.yggdrasil),
        throwsA(isA<EngineFailure>()),
      );
      await staysAway();
      await hub.close();

      // It is so from the start, and nothing is lost.
      hub = await MessengerHub.open(profile);
      expect(hub.network.mode, NetworkMode.tor);
      expect(hub.directPort, isNull);
      expect(hub.routeStatus(PeerRoute.yggdrasil), isNull);
      await hub.network.reset();
      expect(hub.network.mode, NetworkMode.tor);
      await hub.network.setPublicPeers(false);
      await hub.setNetworkMode(NetworkMode.overlays);
      expect(hub.directPort, isNull);
      await eventually(
        () async => hub.routeStatus(PeerRoute.yggdrasil)?.ready ?? false,
        timeout: const Duration(seconds: 30),
      );
      // Yggdrasil goes on, and nobody connects directly.
      await hub.setNetworkMode(NetworkMode.mesh);
      expect(hub.directPort, isNull);
      expect(hub.hidesAddress, isTrue);
      expect(hub.routeStatus(PeerRoute.yggdrasil)?.ready, isTrue);
      await expectLater(
        hub.startRoute(PeerRoute.tor),
        throwsA(isA<EngineFailure>()),
      );
      await expectLater(
        hub.engine.connect(friend, PeerRoute.direct, '127.0.0.1:$port'),
        throwsA(isA<EngineFailure>()),
      );
      await staysAway();
      await hub.setNetworkMode(NetworkMode.any);
      expect(hub.directPort, port);
      await eventually(() async {
        if (!online()) await dial();
        return online();
      });
      await hub.close();

      // Settings that cannot be read allow the least.
      await File('${directory.path}/network-settings').writeAsString('x');
      hub = await MessengerHub.open(profile);
      expect(hub.network.mode, NetworkMode.tor);
      expect(hub.directPort, isNull);
      await hub.close();
    },
    skip: !Platform.isWindows,
  );

  testWidgets(
    'erasing from the settings replaces the screen and the data',
    (tester) async {
      final directory = await Directory.systemTemp.createTemp('2pchat-erase-');
      final profile = _TestProfile(directory);
      var opened = 0;
      await completeProfile(tester, profile);
      await tester.pumpWidget(
        TwopchatApp(
          profile: profile,
          introduce: false,
          openStore: () {
            opened++;
            return SqliteChatStore.open(
              path.join(directory.path, 'local_chats.sqlite3'),
            );
          },
        ),
      );
      Future<void> shown(Finder finder) => eventually(() async {
        await tester.pump(const Duration(milliseconds: 50));
        return finder.evaluate().isNotEmpty;
      });
      final input = find.byKey(const ValueKey('message-input'));
      await shown(input);
      await tester.enterText(input, 'must disappear');
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('save-message')));
      await shown(find.byType(SelectableText));

      await tester.tap(
        find.descendant(
          of: find.byType(NavigationRail),
          matching: find.byIcon(Icons.settings_outlined),
        ),
      );
      final erase = find.byKey(const ValueKey('settings-erase'));
      await shown(find.byType(SettingsPage));
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(
        erase,
        300,
        scrollable: find
            .descendant(
              of: find.byType(SettingsPage),
              matching: find.byType(Scrollable),
            )
            .first,
      );
      await tester.pumpAndSettle();
      await tester.tap(erase);
      final confirm = find.byKey(const ValueKey('erase-confirm'));
      await shown(confirm);
      await tester.pumpAndSettle();
      await tester.tap(confirm);
      await eventually(() async {
        await tester.pump(const Duration(milliseconds: 50));
        return opened == 2;
      });
      // Nothing of the profile is left: it starts anew.
      await shown(find.byType(OnboardingPage));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.text('must disappear'), findsNothing);
      expect(find.byType(SelectableText), findsNothing);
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
