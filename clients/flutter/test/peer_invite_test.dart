import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:twopchat_preview/l10n/app_localizations.dart';
import 'package:twopchat_preview/peer/peer_invite_view.dart';
import 'package:twopchat_preview/peer/peer_routes.dart';
import 'package:twopchat_preview/profile/peer_invite.dart';

void main() {
  final fingerprint = base64Encode(List.filled(32, 251));
  const onion =
      'pg6mmjiyjmcrsslvykfwnntlaru7p5svn6y2ymmju6nubxndf4pscryd.onion';

  test('reads the full fingerprint from a link or from plain text', () {
    final expected = (fingerprint: fingerprint, address: null);
    expect(parsePeerInvite(peerInviteLink(fingerprint)), expected);
    expect(parsePeerInvite(' $fingerprint\n'), expected);
  });

  test('rejects ambiguous invitations and non-canonical fingerprints', () {
    final link = peerInviteLink(fingerprint);
    for (final invalid in [
      '$link&key=another',
      '$link#fragment',
      link.replaceFirst('/v1', '/v2'),
      link.replaceFirst('twopchat:', 'https:'),
      '${'A' * 42}B=',
      'A' * (maxPeerInviteLength + 1),
    ]) {
      expect(parsePeerInvite(invalid), isNull);
    }
  });

  test(
    'round-trips route addresses, including a fully escaped fingerprint',
    () {
      final key = base64Encode(List.filled(32, 255));
      for (final (route, endpoint) in [
        (PeerRoute.yggdrasil, '[200:1234::5678]:65535'),
        (PeerRoute.yggdrasil, '[3ff::1]:443'),
        (PeerRoute.tor, '$onion:52341'),
      ]) {
        final address = PeerInviteAddress.parse(route, endpoint)!;
        final link = peerInviteLink(key, address: address);
        final invite = parsePeerInvite(link)!;
        expect(invite.fingerprint, key);
        expect(invite.address?.route, route);
        expect(invite.address?.endpoint, endpoint);
      }
    },
  );

  test(
    'rejects route confusion, extra parameters, and malformed addresses',
    () {
      String link(String route, String address) => Uri(
        scheme: 'twopchat',
        host: 'invite',
        path: '/v2',
        queryParameters: {'key': fingerprint, 'route': route, 'addr': address},
      ).toString();

      final valid = link('yggdrasil', '[200::1]:443');
      for (final invalid in [
        '$valid&route=yggdrasil',
        '$valid&addr=%5B200%3A%3A2%5D%3A443',
        '$valid#',
        valid.replaceFirst('/v2', '/v1'),
        link('direct', '127.0.0.1:443'),
        link('tor', '[200::1]:443'),
        link('tor', 'example.org:443'),
        link('tor', '$onion:0'),
        link('tor', '${onion.replaceFirst('d.onion', 'c.onion')}:443'),
        link('yggdrasil', '$onion:443'),
        link('yggdrasil', '[fe80::1]:443'),
        link('yggdrasil', '[200::1%lo]:443'),
        link('yggdrasil', '[200::1]:65536'),
        link('yggdrasil', '[200::1]:0443'),
        link('yggdrasil', '[200::1]:443\n'),
      ]) {
        expect(parsePeerInvite(invalid), isNull, reason: invalid);
      }
    },
  );

  testWidgets('shows the invitation link as a QR code', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('en'),
        localizationsDelegates: const [
          AppLocalizations.delegate,
          ...GlobalMaterialLocalizations.delegates,
        ],
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(body: SharePeerInvite(fingerprint: fingerprint)),
      ),
    );
    await tester.tap(find.text('Invitation'));
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(find.byType(QrImageView), findsOneWidget);
    expect(find.text('Copy invitation link'), findsOneWidget);
  });

  testWidgets('shows and copies a route invitation on a narrow screen', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(360, 640));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final messenger = tester.binding.defaultBinaryMessenger;
    String? copied;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        copied = (call.arguments as Map)['text'] as String;
      }
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
    );
    final address = PeerInviteAddress.parse(PeerRoute.tor, '$onion:443');
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('en'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: SharePeerInvite(fingerprint: fingerprint, address: address),
        ),
      ),
    );
    await tester.tap(find.text('Invitation'));
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(find.text('Tor'), findsOneWidget);
    expect(find.byType(QrImageView), findsOneWidget);
    await tester.tap(find.text('Copy invitation link'));
    await tester.pumpAndSettle();
    expect(parsePeerInvite(copied!)?.address?.endpoint, '$onion:443');
  });
}
