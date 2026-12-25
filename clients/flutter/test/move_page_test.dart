import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:twopchat_preview/l10n/app_localizations.dart';
import 'package:twopchat_preview/profile/backup/backup_file.dart';
import 'package:twopchat_preview/profile/backup/move_page.dart';

class _Backup extends Fake implements OpenBackup {
  @override
  bool moved = false;
}

Finder _key(String key) => find.byKey(ValueKey(key));

Widget _app(Widget home) => MaterialApp(
  locale: const Locale('en'),
  localizationsDelegates: const [
    AppLocalizations.delegate,
    ...GlobalMaterialLocalizations.delegates,
  ],
  supportedLocales: AppLocalizations.supportedLocales,
  home: home,
);

void main() {
  /// Lets sockets and files go on until [finder] finds something.
  Future<void> until(WidgetTester tester, Finder finder) async {
    for (var i = 0; i < 200 && finder.evaluate().isEmpty; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump(const Duration(milliseconds: 20));
    }
    expect(finder, findsOneWidget);
  }

  testWidgets('a profile moves from one page to the other', (tester) async {
    tester.view.physicalSize = const Size(1600, 1200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final folder = (await tester.runAsync(
      () => Directory.systemTemp.createTemp('move-page-'),
    ))!;
    addTearDown(() => folder.deleteSync(recursive: true));
    final steps = <String>[];
    final backup = _Backup();
    OpenBackup? result;

    Widget page(String key, MovePage page) => Expanded(
      child: _app(
        Builder(
          builder: (context) => TextButton(
            key: ValueKey(key),
            onPressed: () async {
              final backup = await Navigator.push<OpenBackup>(
                context,
                MaterialPageRoute(builder: (_) => page),
              );
              result ??= backup;
            },
            child: Text(key),
          ),
        ),
      ),
    );
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: Row(
          children: [
            page(
              'old',
              MovePage(
                source: MoveSource(
                  write: (target, _, onMessages) async {
                    steps.add('write');
                    onMessages(3);
                    await File(target).writeAsString('profile');
                    return 0;
                  },
                  setOffline: (offline) async => steps.add('offline $offline'),
                  switchOff: () async => steps.add('off'),
                  onMoved: () => steps.add('moved'),
                ),
                addresses: () async => ['127.0.0.1'],
                folder: () async => folder,
              ),
            ),
            page(
              'new',
              MovePage(
                addresses: () async => ['127.0.0.1'],
                folder: () async => folder,
                open: (file, _) async {
                  steps.add(await File(file.path).readAsString());
                  return backup;
                },
              ),
            ),
          ],
        ),
      ),
    );
    await tester.tap(_key('old'));
    await until(tester, _key('move-code'));
    String? copied;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          copied = (call.arguments as Map)['text'] as String;
        }
        return call.method == 'Clipboard.getData' ? {'text': copied} : null;
      },
    );
    await tester.pumpAndSettle();
    await tester.tap(_key('move-copy'));
    await tester.tap(_key('new'));
    await tester.pump(const Duration(seconds: 1));
    await tester.pump(const Duration(seconds: 1));
    await tester.tap(_key('move-paste').last);
    await until(tester, _key('move-start'));
    for (var i = 0; i < 100 && _key('move-check').evaluate().length < 2; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump();
    }
    final numbers = tester.widgetList<Text>(_key('move-check')).toList();
    expect(numbers, hasLength(2));
    expect(numbers.first.data, numbers.last.data);
    expect(steps, isEmpty);

    await tester.tap(_key('move-start'));
    for (var i = 0; i < 200 && (result == null || steps.last != 'moved'); i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump(const Duration(milliseconds: 20));
    }
    expect(steps, ['offline true', 'write', 'profile', 'off', 'moved']);
    expect(result, same(backup));
    expect(backup.moved, isTrue);
    await tester.pumpAndSettle();
    expect(find.byType(MovePage), findsNothing);
  });

  testWidgets('without a network the page says so', (tester) async {
    await tester.pumpWidget(_app(MovePage(addresses: () async => [])));
    await tester.pumpAndSettle();
    expect(_key('move-problem'), findsOneWidget);
    expect(find.textContaining('isn’t on a local network'), findsOneWidget);
  });

  testWidgets('a moved profile is erased or returned after a question', (
    tester,
  ) async {
    final chosen = <String>[];
    await tester.pumpWidget(
      _app(
        MovedPage(
          onErase: () => chosen.add('erase'),
          onReturn: () => chosen.add('return'),
        ),
      ),
    );
    for (final choice in ['erase', 'return']) {
      await tester.tap(_key('moved-$choice'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(chosen, isNot(contains(choice)));
      await tester.tap(_key('moved-$choice'));
      await tester.pumpAndSettle();
      await tester.tap(_key('moved-confirm'));
      await tester.pumpAndSettle();
      expect(chosen.last, choice);
    }
  });
}
