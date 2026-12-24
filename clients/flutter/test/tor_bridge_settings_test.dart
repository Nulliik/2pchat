import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:twopchat_preview/l10n/app_localizations.dart';
import 'package:twopchat_preview/messenger/messenger_hub.dart';
import 'package:twopchat_preview/messenger/tor_bridge_settings.dart';
import 'package:twopchat_preview/messenger/tor_bridges.dart';
import 'package:twopchat_preview/network/network_page.dart';
import 'package:twopchat_preview/network/network_settings.dart';
import 'package:twopchat_preview/peer/peer_routes.dart';
import 'package:twopchat_preview/profile/preview_profile.dart';

const _line =
    'obfs4 1.2.3.4:443 D9A82D2F9C2F65A18407B1D2B764F130847F8B5D cert=a';

void main() {
  Future<void> open(WidgetTester tester, Widget page) async {
    tester.view.physicalSize = const Size(400, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('ru'),
        localizationsDelegates: const [
          AppLocalizations.delegate,
          ...GlobalMaterialLocalizations.delegates,
        ],
        supportedLocales: AppLocalizations.supportedLocales,
        home: page,
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> chooser(WidgetTester tester, _Hub hub) => open(
    tester,
    Scaffold(
      body: SingleChildScrollView(child: TorBridgeChooser(hub: hub)),
    ),
  );

  final apply = find.byKey(const ValueKey('bridges-apply'));

  testWidgets('the way can be changed while Tor runs', (tester) async {
    final hub = _Hub()..used = const [];
    await open(tester, TorSettingsPage(hub: hub));
    expect(find.text('Как Tor подключается к сети'), findsOneWidget);
    expect(apply, findsNothing);

    await tester.tap(find.byKey(const ValueKey('bridge-auto')));
    await tester.pumpAndSettle();
    expect(hub.choice.saved.mode, TorBridgeMode.auto);
    expect(hub.applied, 0);

    await tester.tap(apply);
    await tester.pumpAndSettle();
    expect(hub.applied, 1);
    expect(hub.used, torBridgeLines(hub.choice.saved));
    expect(apply, findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a stopped Tor needs no restart', (tester) async {
    final hub = _Hub();
    await chooser(tester, hub);
    await tester.tap(find.byKey(const ValueKey('bridge-snowflake')));
    await tester.pumpAndSettle();
    expect(hub.choice.saved.mode, TorBridgeMode.snowflake);
    expect(apply, findsNothing);
  });

  testWidgets('wrong lines are named and not saved', (tester) async {
    final hub = _Hub()..used = const [];
    await chooser(tester, hub);
    await tester.tap(find.byKey(const ValueKey('bridge-custom')));
    await tester.pumpAndSettle();
    expect(find.textContaining('хотя бы одну строку'), findsOneWidget);

    final lines = find.byKey(const ValueKey('bridge-lines'));
    await tester.enterText(lines, '$_line\nобычный текст');
    await tester.pumpAndSettle();
    expect(find.textContaining('Строка 2:'), findsOneWidget);
    expect(hub.choice.saved, noTorBridges);
    expect(apply, findsNothing);

    await tester.enterText(lines, _line);
    await tester.pumpAndSettle();
    expect(hub.choice.saved.mode, TorBridgeMode.custom);
    expect(hub.choice.saved.custom, [_line]);
    expect(apply, findsOneWidget);
  });

  testWidgets('a damaged choice asks for a new one', (tester) async {
    final hub = _Hub()..choice.damaged = true;
    await chooser(tester, hub);
    expect(find.textContaining('повреждён'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('bridge-none')));
    await tester.pumpAndSettle();
    expect(find.textContaining('повреждён'), findsNothing);
    expect(hub.choice.saved.mode, TorBridgeMode.none);
  });
}

class _Hub extends Fake with ChangeNotifier implements MessengerHub {
  final choice = _Store();

  @override
  TorBridgeStore get bridges => choice;

  /// The bridges Tor runs with; null while it is stopped.
  List<String>? used;
  int applied = 0;

  @override
  late final network = NetworkSettings(const PreviewProfile());

  @override
  RouteStatus? routeStatus(PeerRoute route) =>
      used == null ? null : routeState(progress: 10).status;

  @override
  bool torBridgesChanged(TorBridgeSettings settings) =>
      used != null && !listEquals(used, torBridgeLines(settings));

  @override
  Future<void> applyTorBridges() async {
    applied++;
    used = torBridgeLines(choice.saved);
    notifyListeners();
  }
}

class _Store extends Fake implements TorBridgeStore {
  TorBridgeSettings saved = noTorBridges;
  bool damaged = false;

  @override
  Future<TorBridgeSettings> load() async =>
      damaged ? throw const FormatException('bridges') : saved;

  @override
  Future<void> save(TorBridgeSettings settings) async => saved = settings;
}
