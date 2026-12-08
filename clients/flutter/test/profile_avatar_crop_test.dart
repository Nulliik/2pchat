import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:twopchat_preview/l10n/app_localizations.dart';
import 'package:twopchat_preview/messenger/profile_avatar_crop.dart';

void main() {
  test('the circle stays inside the picture', () {
    const tall = Size(100, 300);
    // Across, it fills the circle; along, it has a circle to spare each way.
    expect(keepInside(tall, (zoom: 1, shift: const Offset(5, -5))), (
      zoom: 1.0,
      shift: const Offset(0, -1),
    ));
    expect(
      avatarSource(tall, (zoom: 1, shift: const Offset(0, -1))),
      const Rect.fromLTWH(0, 200, 100, 100),
    );
    // Twice as close, half as much is taken, and it may move across too.
    final close = keepInside(tall, (zoom: 2, shift: const Offset(5, 0)));
    expect(close, (zoom: 2.0, shift: const Offset(0.5, 0)));
    expect(avatarSource(tall, close), const Rect.fromLTWH(0, 125, 50, 50));
    expect(keepInside(tall, (zoom: 9, shift: Offset.zero)).zoom, 5);
  });

  testWidgets('a tall picture is moved up and down, and that part is kept', (
    tester,
  ) async {
    // Red above, blue below.
    final bytes = (await tester.runAsync(_photo))!;
    Uint8List? result;
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: ElevatedButton(
                onPressed: () async => result = await Navigator.of(context)
                    .push<Uint8List>(
                      MaterialPageRoute(
                        builder: (_) => ProfileAvatarCropPage(bytes: bytes),
                      ),
                    ),
                child: const Text('Open crop'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open crop'));
    await tester.pump();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 100)),
    );
    await tester.pumpAndSettle();

    final canvas = find.byKey(const ValueKey('profile-crop-canvas'));
    expect(canvas, findsOneWidget);
    // Pulled up: the lower, blue part comes under the circle.
    await tester.drag(canvas, const Offset(0, -2000));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('profile-crop-done')));
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 300)),
    );
    await tester.pumpAndSettle();
    expect(result, isNotNull);
    final color = (await tester.runAsync(() => _middle(result!)))!;
    expect(color, (r: 0, g: 0, b: 255));
    expect(tester.takeException(), isNull);
  });
}

Future<Uint8List> _photo() async {
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder);
  canvas.drawRect(
    const Rect.fromLTWH(0, 0, 120, 120),
    Paint()..color = const Color(0xffff0000),
  );
  canvas.drawRect(
    const Rect.fromLTWH(0, 120, 120, 120),
    Paint()..color = const Color(0xff0000ff),
  );
  final image = await recorder.endRecording().toImage(120, 240);
  final data = await image.toByteData(format: ui.ImageByteFormat.png);
  image.dispose();
  return data!.buffer.asUint8List();
}

Future<({int r, int g, int b})> _middle(Uint8List png) async {
  final codec = await ui.instantiateImageCodec(png);
  final image = (await codec.getNextFrame()).image;
  final data = (await image.toByteData())!;
  final at = (image.height ~/ 2 * image.width + image.width ~/ 2) * 4;
  image.dispose();
  return (
    r: data.getUint8(at),
    g: data.getUint8(at + 1),
    b: data.getUint8(at + 2),
  );
}
