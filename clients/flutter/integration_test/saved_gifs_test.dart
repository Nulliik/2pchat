import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:twopchat_preview/l10n/app_localizations.dart';
import 'package:twopchat_preview/media/gif_sheet.dart';
import 'package:twopchat_preview/media/saved_gifs.dart';
import 'package:twopchat_preview/messenger/messenger_hub.dart';
import 'package:twopchat_preview/profile/preview_profile.dart';

import 'sample_media.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('GIFs are kept sealed, chosen from the sheet and sent', (
    tester,
  ) async {
    final directory = await Directory.systemTemp.createTemp('2pchat-gifs-');
    final profile = _TestProfile(directory);
    var hub = await MessengerHub.open(profile);
    addTearDown(() async {
      await hub.close();
      await directory.delete(recursive: true);
    });
    final gif = base64Decode(sampleGif);

    // Only a GIF is kept, and only once.
    expect(await hub.gifs.add(Uint8List.fromList([1, 2, 3])), isFalse);
    expect(await hub.gifs.add(gif), isTrue);
    expect(await hub.gifs.add(gif), isTrue);
    expect(hub.gifs.gifs, hasLength(1));
    final saved = hub.gifs.gifs.single;
    expect(saved.id, SavedGifs.digest(gif));
    expect(await hub.gifs.picture(saved), gif);

    // Nothing of it is in the clear in the profile.
    final marker = latin1.decode(gif.sublist(0, 64));
    await for (final entry in directory.list(recursive: true)) {
      if (entry is! File) continue;
      final List<int> bytes;
      try {
        bytes = await entry.readAsBytes();
      } on FileSystemException {
        continue; // A lock file the engine holds.
      }
      expect(
        latin1.decode(bytes, allowInvalid: true).contains(marker),
        isFalse,
        reason: entry.path,
      );
    }

    // It is still there after a restart.
    await hub.close();
    hub = await MessengerHub.open(profile);
    expect(hub.gifs.gifs.single.id, saved.id);

    // The sheet gives it back to send.
    SavedGif? chosen;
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
              onPressed: () async =>
                  chosen = await chooseSavedGif(context, hub.gifs),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(ValueKey('gif-${saved.id}')));
    await tester.pumpAndSettle();
    expect(chosen?.id, saved.id);

    final friend = base64Encode(List.filled(32, 5));
    await hub.saveContact(friend, 'Friend');
    await hub.sendGif(friend, chosen!);
    final sent = (await hub.page(friend)).messages.single;
    expect(sent.file!.name, endsWith('.gif'));
    expect(sent.file!.size, gif.length);

    // Removed from the menu of a long press, it is gone.
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    await tester.longPress(find.byKey(ValueKey('gif-${saved.id}')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('gif-remove')));
    await tester.pumpAndSettle();
    expect(hub.gifs.gifs, isEmpty);
    expect(find.byKey(const ValueKey('gif-add-first')), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  }, skip: !Platform.isWindows);
}

class _TestProfile extends PreviewProfile {
  const _TestProfile(this.folder);

  final Directory folder;

  @override
  Future<Directory> directory() async => folder;
}
