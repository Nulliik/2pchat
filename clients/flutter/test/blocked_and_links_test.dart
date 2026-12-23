import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:twopchat_preview/engine/engine_service.dart';
import 'package:twopchat_preview/l10n/app_localizations.dart';
import 'package:twopchat_preview/messenger/blocked.dart';
import 'package:twopchat_preview/messenger/link_card.dart';
import 'package:twopchat_preview/messenger/messenger_hub.dart';

const _peer = '4OvaA4vki7RDqdMJvLCIovjwjUE0UCBNcvxzF/9sfy0=';

void main() {
  Future<void> open(WidgetTester tester, Widget child) => tester.pumpWidget(
    MaterialApp(
      locale: const Locale('en'),
      localizationsDelegates: const [
        AppLocalizations.delegate,
        ...GlobalMaterialLocalizations.delegates,
      ],
      supportedLocales: AppLocalizations.supportedLocales,
      home: Scaffold(body: child),
    ),
  );
  Finder key(String name) => find.byKey(ValueKey(name));

  testWidgets('a block is confirmed, and lifted at once', (tester) async {
    final hub = _Hub();
    await open(
      tester,
      Builder(
        builder: (context) => TextButton(
          onPressed: () => toggleBlocked(context, hub, _peer),
          child: const Text('toggle'),
        ),
      ),
    );
    await tester.tap(find.text('toggle'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(hub.blocked, isEmpty);

    await tester.tap(find.text('toggle'));
    await tester.pumpAndSettle();
    await tester.tap(key('contact-block-confirm'));
    await tester.pumpAndSettle();
    expect(hub.blocked, [_peer]);

    await tester.tap(find.text('toggle'));
    await tester.pumpAndSettle();
    expect(hub.blocked, isEmpty);
  });

  testWidgets('blocked people are listed and can be let in again', (
    tester,
  ) async {
    final hub = _Hub();
    await hub.setBlocked(_peer, true);
    await open(tester, BlockedPage(hub: hub));
    expect(key('blocked-$_peer'), findsOneWidget);
    await tester.tap(find.text('Unblock'));
    await tester.pumpAndSettle();
    expect(key('blocked-$_peer'), findsNothing);
  });

  testWidgets('a link is looked up only if the user turned it on', (
    tester,
  ) async {
    final hub = _Hub();
    const text = 'see http://a.example and https://b.example/page';
    expect(LinkCard.of(hub, text), isNull);
    hub.linkPreviews = true;
    expect(LinkCard.of(hub, 'http://a.example'), isNull);
    await open(tester, LinkCard.of(hub, text, torOnly: true)!);
    await tester.pumpAndSettle();
    expect(hub.asked, [('https://b.example/page', true)]);
    expect(find.text('A title'), findsOneWidget);
    expect(find.text('b.example'), findsOneWidget);
  });
}

class _Hub extends Fake with ChangeNotifier implements MessengerHub {
  final _blocked = <String>[];
  final asked = <(String, bool)>[];

  @override
  bool linkPreviews = false;

  @override
  List<String> get blocked => _blocked;

  @override
  bool isBlocked(String peer) => _blocked.contains(peer);

  @override
  HubThread? thread(String fingerprint) => null;

  @override
  Future<void> setBlocked(String peer, bool value) async {
    value ? _blocked.add(peer) : _blocked.remove(peer);
    notifyListeners();
  }

  @override
  Future<LinkPreview?> linkPreview(
    String address, {
    bool torOnly = false,
  }) async {
    asked.add((address, torOnly));
    return (site: 'b.example', title: 'A title', text: '', picture: null);
  }
}
