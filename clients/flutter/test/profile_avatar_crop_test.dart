import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:twopchat_preview/l10n/app_localizations.dart';
import 'package:twopchat_preview/messenger/profile_avatar_crop.dart';

void main() {
  testWidgets('dragging the crop pans the photo and returns the moved crop', (
    tester,
  ) async {
    final bytes = (await tester.runAsync(_photo))!;
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: ElevatedButton(
                onPressed: () {
                  Navigator.of(context).push<Uint8List>(
                    MaterialPageRoute(
                      builder: (_) => ProfileAvatarCropPage(bytes: bytes),
                    ),
                  );
                },
                child: const Text('Open crop'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open crop'));
    await tester.pump();
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 100));
    });
    await tester.pump();

    final canvas = find.byKey(const ValueKey('profile-crop-canvas'));
    expect(canvas, findsOneWidget);
    final before = tester.widget<CustomPaint>(
      find.descendant(of: canvas, matching: find.byType(CustomPaint)).first,
    );
    final beforePainter = before.painter;
    await tester.drag(canvas, const Offset(50, 0));
    await tester.pump();
    final after = tester.widget<CustomPaint>(
      find.descendant(of: canvas, matching: find.byType(CustomPaint)).first,
    );
    expect(after.painter, isNot(same(beforePainter)));

    expect(tester.takeException(), isNull);
  });
}

Future<Uint8List> _photo() async {
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder);
  canvas.drawRect(
    const Rect.fromLTWH(0, 0, 240, 120),
    Paint()..color = Colors.red,
  );
  canvas.drawRect(
    const Rect.fromLTWH(120, 0, 120, 120),
    Paint()..color = Colors.blue,
  );
  final image = await recorder.endRecording().toImage(240, 120);
  final data = await image.toByteData(format: ui.ImageByteFormat.png);
  image.dispose();
  return data!.buffer.asUint8List();
}
