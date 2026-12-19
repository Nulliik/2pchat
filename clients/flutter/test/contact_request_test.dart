import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:twopchat_preview/l10n/app_localizations.dart';
import 'package:twopchat_preview/messenger/contact_requests.dart';
import 'package:twopchat_preview/messenger/messenger_hub.dart';
import 'package:twopchat_preview/profile/user_profile.dart';

const _peer = '4OvaA4vki7RDqdMJvLCIovjwjUE0UCBNcvxzF/9sfy0=';

void main() {
  Future<void> open(WidgetTester tester, _Hub hub) async {
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('ru'),
        localizationsDelegates: [
          AppLocalizations.delegate,
          ...GlobalMaterialLocalizations.delegates,
        ],
        supportedLocales: AppLocalizations.supportedLocales,
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () => answerContactRequest(context, hub, _peer),
            child: const Text('open'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
  }

  String field(WidgetTester tester) => tester
      .widget<TextField>(find.byKey(const ValueKey('request-name')))
      .controller!
      .text;

  testWidgets('shows the stated name as a claim and offers it', (tester) async {
    final hub = _Hub();
    await open(tester, hub);
    expect(find.byKey(const ValueKey('request-stated')), findsNothing);
    expect(field(tester), isEmpty);

    // The name may come after the dialog opened.
    hub.state(const UserProfile(name: 'Мама'));
    await tester.pump();
    expect(find.text('Мама'), findsNWidgets(2));
    expect(find.text('Так себя называет'), findsOneWidget);
    expect(field(tester), 'Мама');

    await tester.tap(find.byKey(const ValueKey('request-accept')));
    await tester.pumpAndSettle();
    expect(hub.accepted, 'Мама');
  });

  testWidgets('keeps the name the user typed', (tester) async {
    final hub = _Hub();
    await open(tester, hub);
    await tester.enterText(find.byKey(const ValueKey('request-name')), 'Ира');
    hub.state(const UserProfile(name: 'Мама'));
    await tester.pump();
    expect(field(tester), 'Ира');
  });
}

class _Hub extends Fake with ChangeNotifier implements MessengerHub {
  UserProfile _stated = const UserProfile();
  String? accepted;

  void state(UserProfile profile) {
    _stated = profile;
    notifyListeners();
  }

  @override
  UserProfile statedProfile(String peer) => _stated;

  @override
  Future<void> acceptRequest(String peer, String name) async => accepted = name;
}
