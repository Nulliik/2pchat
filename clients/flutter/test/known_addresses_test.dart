import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:twopchat_preview/l10n/app_localizations.dart';
import 'package:twopchat_preview/messenger/known_addresses.dart';

final _onion = '${'a' * 55}d.onion';

void main() {
  test('each address is listed once, by kind', () {
    final shown = shownAddresses([
      '192.168.1.5:21000',
      '[200:1::1]:21001',
      '203.0.113.7:21000',
      '192.168.1.5:50001', // an older port
      '[::ffff:192.168.1.5]:21000', // the same in another spelling
      '[0200:0001:0:0:0:0:0:1]:21001',
      '[201:2::2]:21001', // an older key
      '$_onion:80',
      '10.0.0.2:21000',
      '[2001:db8::1]:21000',
    ]);
    expect(shown, [
      (kind: AddressKind.internet, endpoint: '203.0.113.7:21000'),
      (kind: AddressKind.internet, endpoint: '[2001:db8::1]:21000'),
      (kind: AddressKind.local, endpoint: '192.168.1.5:21000'),
      (kind: AddressKind.local, endpoint: '10.0.0.2:21000'),
      (kind: AddressKind.yggdrasil, endpoint: '[200:1::1]:21001'),
      (kind: AddressKind.tor, endpoint: '$_onion:80'),
    ]);
  });

  test('what leads nowhere is left out', () {
    expect(
      shownAddresses([
        '',
        'example.org:5',
        '127.0.0.1:5',
        '[::1]:5',
        '0.0.0.0:5',
        '169.254.1.1:5',
        '[fe80::1]:5',
        '192.0.2.1',
        '192.0.2.1:0',
        '192.0.2.1:70000',
      ]),
      isEmpty,
    );
    expect(shownAddresses(['100.64.1.1:5', '172.16.0.1:5', '172.32.0.1:5']), [
      (kind: AddressKind.internet, endpoint: '172.32.0.1:5'),
      (kind: AddressKind.local, endpoint: '100.64.1.1:5'),
      (kind: AddressKind.local, endpoint: '172.16.0.1:5'),
    ]);
  });

  testWidgets('one of each kind is shown, and all on request', (tester) async {
    Future<void> pump(List<String> endpoints) => tester.pumpWidget(
      MaterialApp(
        locale: const Locale('ru'),
        supportedLocales: AppLocalizations.supportedLocales,
        localizationsDelegates: const [
          AppLocalizations.delegate,
          ...GlobalMaterialLocalizations.delegates,
        ],
        home: Scaffold(
          body: SingleChildScrollView(
            child: SizedBox(
              width: 320,
              child: KnownAddresses(endpoints: endpoints),
            ),
          ),
        ),
      ),
    );
    await pump(const []);
    expect(find.text('Известные адреса'), findsNothing);
    await pump(['203.0.113.7:21000', '192.168.1.5:21000', '$_onion:80']);
    expect(find.text('Известные адреса'), findsOneWidget);
    expect(find.byKey(const ValueKey('known-addresses-all')), findsNothing);
    await pump(['192.168.1.5:21000', '10.0.0.2:21000', '$_onion:80']);
    expect(find.text('10.0.0.2:21000'), findsNothing);
    await tester.tap(find.text('Показать все (3)'));
    await tester.pump();
    expect(find.text('10.0.0.2:21000'), findsOneWidget);
    await tester.tap(find.text('Свернуть'));
    await tester.pump();
    expect(find.text('10.0.0.2:21000'), findsNothing);
  });
}
