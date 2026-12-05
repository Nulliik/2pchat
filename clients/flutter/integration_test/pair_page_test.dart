import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:twopchat_preview/l10n/app_localizations.dart';
import 'package:twopchat_preview/messenger/messenger_hub.dart';
import 'package:twopchat_preview/messenger/pair_page.dart';
import 'package:twopchat_preview/profile/preview_profile.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('adding a friend starts with their address; the rest waits '
      'under other ways', (tester) async {
    final directory = await Directory.systemTemp.createTemp('2pchat-pair-');
    final hub = await MessengerHub.open(_TestProfile(directory));
    addTearDown(() async {
      await hub.close();
      await directory.delete(recursive: true);
    });
    await hub.saveOwnProfile(hub.ownProfile.copyWith(name: 'Anna'));
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('en'),
        supportedLocales: AppLocalizations.supportedLocales,
        localizationsDelegates: const [
          AppLocalizations.delegate,
          ...GlobalMaterialLocalizations.delegates,
        ],
        home: PairPage(hub: hub),
      ),
    );
    await tester.pumpAndSettle();

    // First the friend's address, then one's own to give.
    final search = find.byKey(const ValueKey('search-address'));
    final own = find.byKey(const ValueKey('my-address'));
    expect(search, findsOneWidget);
    expect(own, findsOneWidget);
    expect(tester.getTopLeft(search).dy, lessThan(tester.getTopLeft(own).dy));
    expect(
      tester.widget<SelectableText>(own).data,
      'Anna#${hub.engine.searchCode}',
    );

    // Invitations and manual connecting are folded away.
    expect(find.byKey(const ValueKey('pair-peer')), findsNothing);
    await tester.ensureVisible(find.byKey(const ValueKey('pair-manual')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('pair-manual')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('pair-peer')), findsOneWidget);

    // A wrong address is explained, not searched.
    await tester.ensureVisible(search);
    await tester.pumpAndSettle();
    await tester.enterText(search, 'anna');
    await tester.tap(find.byKey(const ValueKey('search-address-find')));
    await tester.pumpAndSettle();
    final strings = AppLocalizations.of(tester.element(search));
    expect(find.text(strings.searchAddressInvalid), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  }, skip: !Platform.isWindows);
}

class _TestProfile extends PreviewProfile {
  const _TestProfile(this.folder);

  final Directory folder;

  @override
  Future<Directory> directory() async => folder;
}
