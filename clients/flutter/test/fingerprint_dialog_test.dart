import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:twopchat_preview/chat/chat_workspace.dart';
import 'package:twopchat_preview/l10n/app_localizations.dart';
import 'package:twopchat_preview/messenger/contact_menu.dart';
import 'package:twopchat_preview/messenger/messenger_hub.dart';
import 'package:twopchat_preview/profile/user_profile.dart';

const _peer = '4OvaA4vki7RDqdMJvLCIovjwjUE0UCBNcvxzF/9sfy0=';

void main() {
  testWidgets('a key warning requires explicit acknowledgement', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('en'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: const Scaffold(),
      ),
    );
    final context = tester.element(find.byType(Scaffold));
    final result = showContactKeyWarning(context, 'Olga');
    await tester.pumpAndSettle();
    await tester.tapAt(const Offset(5, 5));
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('Olga'), findsOneWidget);
    expect(
      find.text(AppLocalizations.of(context).contactKeyMismatch),
      findsOneWidget,
    );
    await tester.tap(
      find.text(MaterialLocalizations.of(context).okButtonLabel),
    );
    await tester.pumpAndSettle();
    await result;
    expect(find.byType(AlertDialog), findsNothing);
  });

  testWidgets('fingerprint dialog shows its QR code and closes cleanly', (
    tester,
  ) async {
    final hub = _Hub();
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('en'),
        localizationsDelegates: const [
          AppLocalizations.delegate,
          ...GlobalMaterialLocalizations.delegates,
        ],
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => showFingerprint(context, hub, _peer),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(find.text('Olga'), findsOneWidget);
    expect(find.byType(QrImageView), findsOneWidget);
    expect(
      find.byKey(const ValueKey('fingerprint-safety-code')),
      findsOneWidget,
    );

    await tester.tap(find.widgetWithText(TextButton, 'Close'));
    await tester.pumpAndSettle();
    expect(find.byType(QrImageView), findsNothing);
  });
}

class _Hub extends Fake with ChangeNotifier implements MessengerHub {
  @override
  String get fingerprint => 'AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=';

  @override
  UserProfile shownProfile(String peer) =>
      const UserProfile(name: 'Olga', about: 'Local');

  @override
  bool isVerified(String peer) => false;

  @override
  HubThread? thread(String peer) => null;

  @override
  String verificationCode(String peer) => 'AAAA BBBB CCCC DDDD EEEE FFFF';

  @override
  Future<bool> identityHistoryWarning(String peer) async => false;
}
