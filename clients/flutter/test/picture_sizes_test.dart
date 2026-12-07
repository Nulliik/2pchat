import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:twopchat_preview/media/picture_sizes.dart';

void main() {
  testWidgets('a picture keeps its place when it is shown again', (
    tester,
  ) async {
    final bytes = await tester.runAsync(() async {
      final recorder = ui.PictureRecorder();
      ui.Canvas(recorder).drawRect(
        const ui.Rect.fromLTWH(0, 0, 200, 100),
        ui.Paint()..color = const ui.Color(0xff3070e0),
      );
      final image = await recorder.endRecording().toImage(200, 100);
      final data = await image.toByteData(format: ui.ImageByteFormat.png);
      image.dispose();
      return data!.buffer.asUint8List();
    });
    const box = ui.Size(360, 280);
    expect(PictureSizes.shown('wide', box), isNull);
    await tester.runAsync(() => PictureSizes.learn('wide', bytes!));
    // As large as fits, its sides as they were.
    expect(PictureSizes.shown('wide', box), const ui.Size(360, 180));
    expect(PictureSizes.of('wide'), const ui.Size(200, 100));

    // What is not a picture is left to be shown as it comes.
    await tester.runAsync(
      () => PictureSizes.learn('broken', bytes!.sublist(0, 20)),
    );
    expect(PictureSizes.shown('broken', box), isNull);
  });
}
