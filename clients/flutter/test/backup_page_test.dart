import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:twopchat_preview/engine/engine_native.dart';
import 'package:twopchat_preview/l10n/app_localizations.dart';
import 'package:twopchat_preview/messenger/file_transfer_files.dart';
import 'package:twopchat_preview/profile/backup/backup_page.dart';

Future<void> _show(WidgetTester tester, Widget page) => tester.pumpWidget(
  MaterialApp(
    locale: const Locale('en'),
    localizationsDelegates: const [
      AppLocalizations.delegate,
      ...GlobalMaterialLocalizations.delegates,
    ],
    supportedLocales: AppLocalizations.supportedLocales,
    home: page,
  ),
);

Finder _key(String key) => find.byKey(ValueKey(key));

Finder _field(String key) =>
    find.descendant(of: _key(key), matching: find.byType(TextField));

void main() {
  testWidgets('a backup needs a password entered twice', (tester) async {
    final written = <(String, String)>[];
    String? name;
    var chosen = true;
    await _show(
      tester,
      BackupPage(
        write: (target, password, onMessages) async {
          onMessages(5);
          written.add((target, password));
          return 1;
        },
        save: (file, export) async {
          name = file;
          await export('/target');
          return chosen;
        },
      ),
    );
    Future<void> save(String password, String again) async {
      await tester.enterText(_field('backup-password'), password);
      await tester.enterText(_field('backup-password-again'), again);
      await tester.ensureVisible(_key('backup-save'));
      await tester.pumpAndSettle();
      await tester.tap(_key('backup-save'));
      await tester.pumpAndSettle();
    }

    await save('short', 'short');
    expect(find.text('At least 8 characters.'), findsOneWidget);
    await save('long enough', 'long enouhg');
    expect(find.text('The passwords don’t match.'), findsOneWidget);
    expect(written, isEmpty);

    // The user closed the dialog that asks where to save.
    chosen = false;
    await save('long enough', 'long enough');
    expect(_key('backup-outcome'), findsNothing);

    chosen = true;
    await save('long enough', 'long enough');
    expect(written.last, ('/target', 'long enough'));
    expect(name, matches(RegExp(r'^2pchat-\d{4}-\d\d-\d\d\.2pbackup$')));
    expect(find.textContaining('The backup is saved.'), findsOneWidget);
    expect(find.textContaining('1 message couldn’t be read'), findsOneWidget);
    expect(
      tester.widget<TextField>(_field('backup-password')).controller!.text,
      isEmpty,
    );
  });

  testWidgets('a failed backup says so', (tester) async {
    await _show(
      tester,
      BackupPage(
        write: (_, _, _) async => throw const EngineFailure('engine'),
        save: (_, export) async {
          await export('/target');
          return true;
        },
      ),
    );
    await tester.enterText(_field('backup-password'), 'long enough');
    await tester.enterText(_field('backup-password-again'), 'long enough');
    await tester.ensureVisible(_key('backup-save'));
    await tester.pumpAndSettle();
    await tester.tap(_key('backup-save'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Couldn’t make the backup'), findsOneWidget);
    expect(_key('backup-save'), findsOneWidget);
  });

  testWidgets('a wrong password can be corrected', (tester) async {
    var code = 'backupPassword';
    await _show(
      tester,
      RestorePage(
        choose: () async =>
            const ChosenFile('/file', 'my.2pbackup', temporary: false),
        open: (_, _) async => throw EngineFailure(code),
      ),
    );
    expect(_key('restore-open'), findsNothing);
    await tester.tap(_key('restore-choose'));
    await tester.pumpAndSettle();
    expect(find.text('my.2pbackup'), findsOneWidget);
    await tester.enterText(_field('restore-password'), 'some password');
    await tester.tap(_key('restore-open'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Wrong password'), findsOneWidget);
    code = 'backup';
    await tester.tap(_key('restore-open'));
    await tester.pumpAndSettle();
    expect(find.textContaining('can’t be opened'), findsOneWidget);
  });
}
