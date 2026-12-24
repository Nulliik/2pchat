import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:twopchat_preview/l10n/app_localizations.dart';
import 'package:twopchat_preview/messenger/messenger_hub.dart';
import 'package:twopchat_preview/stickers/sticker_message.dart';
import 'package:twopchat_preview/stickers/sticker_pack_preview.dart';
import 'package:twopchat_preview/stickers/sticker_packs.dart';

void main() {
  final stickerImage = base64Decode(
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==',
  );
  const pack = StickerPack(
    key: '',
    id: 'friends',
    title: 'Friends',
    author: 'Mira',
    stickers: [
      (id: 'hello', emoji: '👋', meta: 'm1'),
      (id: 'tea', emoji: '🍵', meta: 'm2'),
    ],
  );

  Widget app({
    required Future<StickerPack> Function() load,
    required Future<void> Function(StickerPack) add,
    required Future<void> Function(StickerPack) discard,
    bool Function(String)? isInstalled,
  }) => MaterialApp(
    locale: const Locale('en'),
    supportedLocales: AppLocalizations.supportedLocales,
    localizationsDelegates: const [
      AppLocalizations.delegate,
      ...GlobalMaterialLocalizations.delegates,
    ],
    home: Builder(
      builder: (context) => Scaffold(
        body: TextButton(
          key: const ValueKey('open-preview'),
          onPressed: () => showStickerPackPreview(
            context: context,
            load: load,
            add: add,
            discard: discard,
            isInstalled: isInstalled,
            picture: (_) async => null,
          ),
          child: const Text('Open'),
        ),
      ),
    ),
  );

  testWidgets('shows the pack contents and discards on close', (tester) async {
    final discarded = <StickerPack>[];
    var added = false;
    await tester.pumpWidget(
      app(
        load: () async => pack,
        add: (_) async {
          added = true;
        },
        discard: (value) async {
          discarded.add(value);
        },
      ),
    );
    await tester.tap(find.byKey(const ValueKey('open-preview')));
    await tester.pumpAndSettle();

    expect(find.text('Friends'), findsOneWidget);
    expect(find.text('Mira'), findsOneWidget);
    expect(find.byKey(const ValueKey('preview-hello')), findsOneWidget);
    expect(find.byKey(const ValueKey('preview-tea')), findsOneWidget);
    expect(added, isFalse);

    await tester.tap(find.byKey(const ValueKey('sticker-pack-preview-close')));
    await tester.pumpAndSettle();
    expect(discarded, [pack]);
    expect(added, isFalse);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'received sticker actions offer pack preview and single sticker',
    (tester) async {
      final asked = <String>[];
      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('en'),
          supportedLocales: AppLocalizations.supportedLocales,
          localizationsDelegates: const [
            AppLocalizations.delegate,
            ...GlobalMaterialLocalizations.delegates,
          ],
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () => showStickerActions(
                  context: context,
                  hub: _UnusedHub(),
                  bytes: stickerImage,
                  name: '2psticker_friends--hello.webp',
                  emoji: '👋',
                  onAsk: (id) async {
                    asked.add(id);
                  },
                  onKeep: (_, _) async {},
                ),
                child: const Text('Open actions'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Open actions'));
      await tester.pumpAndSettle();
      expect(find.text('View pack'), findsOneWidget);
      expect(find.text('Add sticker'), findsOneWidget);
      await tester.tap(find.text('View pack'));
      await tester.pumpAndSettle();
      expect(asked, ['friends']);
      expect(
        find.text('Request sent. The preview will open when the pack arrives.'),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('an installed pack opens locally without requesting it', (
    tester,
  ) async {
    var viewed = false;
    var asked = false;
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('en'),
        supportedLocales: AppLocalizations.supportedLocales,
        localizationsDelegates: const [
          AppLocalizations.delegate,
          ...GlobalMaterialLocalizations.delegates,
        ],
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () => showStickerActions(
                context: context,
                hub: _UnusedHub(),
                bytes: stickerImage,
                name: '2psticker_friends--hello.webp',
                emoji: '👋',
                onViewPack: () async => viewed = true,
                onAsk: (_) async => asked = true,
                onKeep: (_, _) async {},
              ),
              child: const Text('Open actions'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open actions'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('View pack'));
    await tester.pumpAndSettle();

    expect(viewed, isTrue);
    expect(asked, isFalse);
    expect(tester.takeException(), isNull);
  });

  testWidgets('adds the pack and keeps its imported stickers', (tester) async {
    final installed = <StickerPack>[];
    final discarded = <StickerPack>[];
    await tester.pumpWidget(
      app(
        load: () async => pack,
        add: (value) async {
          installed.add(value);
        },
        discard: (value) async {
          discarded.add(value);
        },
      ),
    );
    await tester.tap(find.byKey(const ValueKey('open-preview')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('sticker-pack-preview-add')));
    await tester.pumpAndSettle();

    expect(installed, [pack]);
    expect(discarded, isEmpty);
    expect(
      find.byKey(const ValueKey('sticker-pack-preview-add')),
      findsNothing,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('an already installed pack cannot be added again', (
    tester,
  ) async {
    final discarded = <StickerPack>[];
    var added = false;
    await tester.pumpWidget(
      app(
        load: () async => pack,
        add: (_) async => added = true,
        discard: (value) async => discarded.add(value),
        isInstalled: (id) => id == pack.id,
      ),
    );
    await tester.tap(find.byKey(const ValueKey('open-preview')));
    await tester.pumpAndSettle();
    expect(find.text('Friends'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('sticker-pack-preview-add')),
      findsNothing,
    );
    expect(added, isFalse);
    await tester.tap(find.byKey(const ValueKey('sticker-pack-preview-close')));
    await tester.pumpAndSettle();
    expect(discarded, [pack]);
  });

  testWidgets('keeps the preview open when adding fails', (tester) async {
    var attempts = 0;
    final installed = <StickerPack>[];
    final discarded = <StickerPack>[];
    await tester.pumpWidget(
      app(
        load: () async => pack,
        add: (value) async {
          attempts++;
          if (attempts == 1) throw StateError('save failed');
          installed.add(value);
        },
        discard: (value) async {
          discarded.add(value);
        },
      ),
    );
    await tester.tap(find.byKey(const ValueKey('open-preview')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('sticker-pack-preview-add')));
    await tester.pumpAndSettle();

    expect(
      find.text('The sticker action couldn’t be completed.'),
      findsOneWidget,
    );
    expect(find.text('Friends'), findsOneWidget);
    expect(discarded, isEmpty);
    await tester.tap(find.byKey(const ValueKey('sticker-pack-preview-add')));
    await tester.pumpAndSettle();
    expect(attempts, 2);
    expect(installed, [pack]);
    expect(discarded, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('the preview fits a narrow phone viewport', (tester) async {
    tester.view
      ..physicalSize = const Size(320, 640)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      app(load: () async => pack, add: (_) async {}, discard: (_) async {}),
    );
    await tester.tap(find.byKey(const ValueKey('open-preview')));
    await tester.pumpAndSettle();

    expect(
      find.byKey(const ValueKey('sticker-pack-preview-grid')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('sticker-pack-preview-add')),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('shows loading and retries a failed pack read', (tester) async {
    final firstLoad = Completer<StickerPack>();
    var attempts = 0;
    final discarded = <StickerPack>[];
    await tester.pumpWidget(
      app(
        load: () {
          attempts++;
          return attempts == 1 ? firstLoad.future : Future.value(pack);
        },
        add: (_) async {},
        discard: (value) async {
          discarded.add(value);
        },
      ),
    );
    await tester.tap(find.byKey(const ValueKey('open-preview')));
    await tester.pump();
    expect(find.text('Loading sticker pack…'), findsOneWidget);
    firstLoad.completeError(StateError('read failed'));
    await tester.pumpAndSettle();
    expect(
      find.text('The sticker action couldn’t be completed.'),
      findsOneWidget,
    );

    await tester.tap(find.byKey(const ValueKey('sticker-pack-preview-retry')));
    await tester.pumpAndSettle();
    expect(find.text('Friends'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('sticker-pack-preview-close')));
    await tester.pumpAndSettle();
    expect(attempts, 2);
    expect(discarded, [pack]);
    expect(tester.takeException(), isNull);
  });
}

class _UnusedHub extends Fake implements MessengerHub {}
