import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:twopchat_preview/engine/engine_service.dart';
import 'package:twopchat_preview/l10n/app_localizations.dart';
import 'package:twopchat_preview/messenger/contact_chat_title.dart';
import 'package:twopchat_preview/messenger/messenger_hub.dart';
import 'package:twopchat_preview/peer/peer_routes.dart';

Widget _title(PeerPresence presence, PeerRoute? route, {bool typing = false}) =>
    MaterialApp(
      locale: const Locale('ru'),
      supportedLocales: AppLocalizations.supportedLocales,
      localizationsDelegates: const [
        AppLocalizations.delegate,
        ...GlobalMaterialLocalizations.delegates,
      ],
      home: Scaffold(
        appBar: AppBar(
          title: ContactChatTitle(
            title: 'Null',
            onTap: () {},
            route: route,
            thread: HubThread(
              peer: 'p',
              title: 'Null',
              presence: presence,
              typing: typing,
              saved: true,
            ),
          ),
        ),
      ),
    );

void main() {
  testWidgets('the chat says what the connection goes over', (tester) async {
    for (final (route, text) in [
      (PeerRoute.direct, 'в сети · напрямую'),
      (PeerRoute.yggdrasil, 'в сети · через Yggdrasil'),
      (PeerRoute.tor, 'в сети · через Tor'),
    ]) {
      await tester.pumpWidget(_title(PeerPresence.online, route));
      expect(find.text(text), findsOneWidget);
    }
    // Typing still wins, and an offline contact has no route.
    await tester.pumpWidget(
      _title(PeerPresence.online, PeerRoute.tor, typing: true),
    );
    expect(find.textContaining('Tor'), findsNothing);
    await tester.pumpWidget(_title(PeerPresence.offline, PeerRoute.yggdrasil));
    expect(find.text('не в сети'), findsOneWidget);
  });
}
