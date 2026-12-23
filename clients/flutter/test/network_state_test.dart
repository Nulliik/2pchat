import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:twopchat_preview/engine/engine_service.dart';
import 'package:twopchat_preview/l10n/app_localizations.dart';
import 'package:twopchat_preview/messenger/contact_menu.dart';
import 'package:twopchat_preview/messenger/messenger_hub.dart';
import 'package:twopchat_preview/network/network_settings.dart';
import 'package:twopchat_preview/peer/peer_routes.dart';
import 'package:twopchat_preview/profile/preview_profile.dart';

final _peer = 'a' * 64;

void main() {
  Future<void> open(WidgetTester tester, _Hub hub) async {
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('ru'),
        supportedLocales: AppLocalizations.supportedLocales,
        localizationsDelegates: const [
          AppLocalizations.delegate,
          ...GlobalMaterialLocalizations.delegates,
        ],
        home: Scaffold(
          appBar: AppBar(
            actions: [ContactMenu(hub: hub, peer: _peer)],
          ),
        ),
      ),
    );
    await tester.tap(find.byKey(const ValueKey('contact-menu')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('contact-network')));
    await tester.pumpAndSettle();
  }

  testWidgets('each address shows its last attempt, and follows it', (
    tester,
  ) async {
    final now = DateTime.now();
    final at = DateTime(now.year, now.month, now.day, 14, 5);
    final hub = _Hub()
      ..known = ['203.0.113.7:21000', '192.168.1.5:21000']
      ..service.tried = [
        (endpoint: '203.0.113.7:21000', at: at, outcome: DialOutcome.running),
        // An older port of the same host is an attempt of its own.
        (
          endpoint: '203.0.113.7:50001',
          at: DateTime(2020, 1, 2, 9, 30),
          outcome: DialOutcome.refused,
        ),
      ];
    await open(tester, hub);

    expect(find.text('в сети · через Yggdrasil'), findsOneWidget);
    expect(find.textContaining('Подключаемся с '), findsOneWidget);
    expect(find.text('203.0.113.7:50001'), findsOneWidget);
    expect(find.textContaining(RegExp('Порт закрыт, .*2020')), findsOneWidget);
    expect(find.text('192.168.1.5:21000'), findsOneWidget);
    expect(find.text('Ещё не пробовали'), findsOneWidget);

    hub.service.tried = [
      (endpoint: '203.0.113.7:21000', at: at, outcome: DialOutcome.silent),
    ];
    await tester.pump(const Duration(seconds: 2));
    await tester.pump();
    expect(find.textContaining('Не ответил, '), findsOneWidget);
    expect(find.textContaining('Подключаемся с '), findsNothing);

    await tester.tap(find.byType(TextButton));
    await tester.pumpAndSettle();
    final asked = hub.service.asked;
    await tester.pump(const Duration(seconds: 10));
    expect(hub.service.asked, asked);
  });

  testWidgets('a failing engine leaves the known addresses', (tester) async {
    final hub = _Hub()
      ..known = ['192.168.1.5:21000']
      ..service.failing = true;
    await open(tester, hub);
    expect(find.text('Ещё не пробовали'), findsOneWidget);
  });

  testWidgets('a contact without addresses says so', (tester) async {
    await open(tester, _Hub());
    expect(find.text('Адреса контакта пока неизвестны.'), findsOneWidget);
  });
}

class _Hub extends Fake with ChangeNotifier implements MessengerHub {
  @override
  bool isBlocked(String peer) => false;

  final service = _Engine();
  List<String> known = const [];

  @override
  EngineService get engine => service;

  @override
  late final network = NetworkSettings(const PreviewProfile());

  @override
  List<String> knownAddresses(String peer) => known;

  @override
  PeerRoute? missingRoute(String peer) => null;

  @override
  bool isMuted(String peer) => false;

  @override
  bool asksNotToForward(String peer) => false;

  @override
  HubThread? thread(String peer) => HubThread(
    peer: peer,
    title: 'Olga',
    presence: PeerPresence.online,
    typing: false,
    saved: true,
  );
}

class _Engine extends Fake with ChangeNotifier implements EngineService {
  List<DialAttempt> tried = const [];
  bool failing = false;
  int asked = 0;

  @override
  PeerState? peer(String fingerprint) => PeerState(
    fingerprint: fingerprint,
    presence: PeerPresence.online,
    route: PeerRoute.yggdrasil,
  );

  @override
  Future<List<DialAttempt>> attempts(String peer) async {
    asked++;
    if (failing) throw const EngineFailure('engine');
    return tried;
  }
}
