import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:twopchat_preview/l10n/app_localizations.dart';
import 'package:twopchat_preview/media/voice_composer.dart';
import 'package:twopchat_preview/messenger/contact_composer.dart';
import 'package:twopchat_preview/messenger/messenger_hub.dart';
import 'package:twopchat_preview/profile/preview_profile.dart';
import 'package:twopchat_preview/theme/twopchat_theme.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('the composer lines up its buttons with one line of text, and '
      'its hint stays on one line', (tester) async {
    final directory = await Directory.systemTemp.createTemp('2pchat-compose-');
    final hub = await MessengerHub.open(_TestProfile(directory));
    final voice = VoiceComposer(hub, base64Encode(List.filled(32, 3)));
    final draft = TextEditingController();
    final focus = FocusNode();
    addTearDown(() async {
      draft.dispose();
      focus.dispose();
      voice.dispose();
      await hub.close();
      await directory.delete(recursive: true);
    });
    Future<void> show({required double width, double text = 1}) =>
        tester.pumpWidget(
          MaterialApp(
            locale: const Locale('ru'),
            supportedLocales: AppLocalizations.supportedLocales,
            localizationsDelegates: const [
              AppLocalizations.delegate,
              ...GlobalMaterialLocalizations.delegates,
            ],
            theme: twopchatTheme(Brightness.dark),
            home: Builder(
              builder: (context) => MediaQuery(
                data: MediaQuery.of(context)
                    .copyWith(textScaler: TextScaler.linear(text)),
                child: Scaffold(
                  body: Align(
                    alignment: Alignment.bottomCenter,
                    child: SizedBox(
                      width: width,
                      child: ContactComposer(
                        draft: draft,
                        focus: focus,
                        voice: voice,
                        editing: false,
                        onChanged: (_) {},
                        onSend: () {},
                        onVoiceError: (_) {},
                        onVoiceShort: () {},
                        onSticker: () {},
                        onAttach: () {},
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
    double middle(String key) => tester.getCenter(find.byKey(ValueKey(key))).dy;

    for (final typed in ['', 'hello']) {
      draft.text = typed;
      await show(width: 800);
      await tester.pumpAndSettle();
      final field = middle('contact-draft');
      for (final key in [
        'contact-attach',
        'contact-sticker',
        if (typed.isNotEmpty) 'contact-send',
      ]) {
        expect(middle(key), closeTo(field, 1), reason: '$key, "$typed"');
      }
    }

    // A narrow phone with large text: the hint is cut, not wrapped.
    draft.text = '';
    await show(width: 340, text: 1.6);
    await tester.pumpAndSettle();
    final field = tester.getSize(find.byKey(const ValueKey('contact-draft')));
    await show(width: 800, text: 1.6);
    await tester.pumpAndSettle();
    final wide = tester.getSize(find.byKey(const ValueKey('contact-draft')));
    expect(field.height, wide.height);
    await tester.pumpWidget(const SizedBox());
  }, skip: !Platform.isWindows);
}

class _TestProfile extends PreviewProfile {
  const _TestProfile(this.folder);

  final Directory folder;

  @override
  Future<Directory> directory() async => folder;
}
