import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:twopchat_preview/l10n/app_localizations.dart';
import 'package:twopchat_preview/messenger/address_search.dart';
import 'package:twopchat_preview/messenger/hub_search.dart';
import 'package:twopchat_preview/messenger/messenger_hub.dart';
import 'package:twopchat_preview/peer/peer_routes.dart';
import 'package:twopchat_preview/profile/invite_links.dart';
import 'package:twopchat_preview/profile/peer_invite.dart';

const _peer = '4OvaA4vki7RDqdMJvLCIovjwjUE0UCBNcvxzF/9sfy0=';

void main() {
  tearDown(() => InviteLinks.debugCanScan = null);

  Future<void> open(
    WidgetTester tester,
    _Search search, {
    String initialText = '',
    ValueChanged<PeerInvite>? onInvite,
    void Function(String peer)? onFound,
  }) => tester.pumpWidget(
    MaterialApp(
      locale: const Locale('ru'),
      localizationsDelegates: const [
        AppLocalizations.delegate,
        ...GlobalMaterialLocalizations.delegates,
      ],
      supportedLocales: AppLocalizations.supportedLocales,
      home: Scaffold(
        body: AddressSearchCard(
          hub: _Hub(),
          searches: [search],
          initialText: initialText,
          onInvite: onInvite,
          onFound: (peer, _, _) => onFound?.call(peer),
        ),
      ),
    ),
  );

  Future<void> startSearch(WidgetTester tester) async {
    await tester.tap(find.byKey(const ValueKey('search-address-find')));
    await tester.pumpAndSettle();
  }

  testWidgets(
    'an opened invitation waits for the user, then finds the friend',
    (tester) async {
      final search = _Search();
      String? found;
      await open(
        tester,
        search,
        initialText: peerNameInviteLink(_peer, 'Анна'),
        onFound: (peer) => found = peer,
      );
      await tester.pumpAndSettle();
      expect(search.asked, isEmpty);

      await startSearch(tester);
      expect(search.asked, [('Анна', peerSearchCode(_peer))]);
      expect(found, _peer);
    },
  );

  testWidgets('an invitation without a name goes to the page', (tester) async {
    final search = _Search();
    PeerInvite? taken;
    await open(
      tester,
      search,
      initialText: peerInviteLink(_peer),
      onInvite: (invite) => taken = invite,
    );
    await startSearch(tester);
    expect(taken?.fingerprint, _peer);
    expect(search.asked, isEmpty);
  });

  testWidgets('a damaged link is named as such', (tester) async {
    final search = _Search();
    await open(tester, search, initialText: 'twopchat://invite/v3?key=x');
    await startSearch(tester);
    expect(find.textContaining('повреждено'), findsOneWidget);
    expect(search.asked, isEmpty);
  });

  group('the scanner', () {
    void answer(WidgetTester tester, Object? Function() reply) {
      InviteLinks.debugCanScan = true;
      const channel = MethodChannel('2pchat/invite');
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        channel,
        (call) async => call.method == 'scan' ? reply() : null,
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          channel,
          null,
        ),
      );
    }

    Future<void> scan(WidgetTester tester) async {
      await tester.tap(find.byKey(const ValueKey('address-scan')));
      await tester.pumpAndSettle();
    }

    testWidgets('searches for the scanned friend at once', (tester) async {
      final search = _Search();
      answer(tester, () => peerNameInviteLink(_peer, 'Анна'));
      await open(tester, search);
      await scan(tester);
      expect(search.asked, [('Анна', peerSearchCode(_peer))]);
    });

    testWidgets('refuses other codes and survives a missing camera', (
      tester,
    ) async {
      final search = _Search();
      Object? Function() reply = () => 'https://example.org';
      answer(tester, () => reply());
      await open(tester, search);
      await scan(tester);
      expect(find.textContaining('не приглашение'), findsOneWidget);

      reply = () => throw PlatformException(code: 'scan');
      await scan(tester);
      expect(find.text('Не удалось открыть камеру.'), findsOneWidget);

      reply = () => null;
      await scan(tester);
      expect(search.asked, isEmpty);
    });
  });
}

class _Hub extends Fake implements MessengerHub {
  @override
  RouteStatus? routeStatus(PeerRoute route) => (
    ready: true,
    failed: false,
    endpoint: null,
    meshPort: null,
    progress: null,
    bootstrapIssue: null,
    links: null,
  );
}

class _Search extends Fake implements HubBitTorrentSearch {
  final asked = <(String, String)>[];

  @override
  PeerRoute? get activeRoute => PeerRoute.yggdrasil;

  @override
  Future<String> findAddress(String name, String code) async {
    asked.add((name, code));
    return _peer;
  }

  @override
  Future<void> stopBitTorrentSearch() async {}
}
