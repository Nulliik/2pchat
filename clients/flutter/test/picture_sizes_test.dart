import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:twopchat_preview/engine/engine_native.dart';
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

  test('pictures shown lately are kept, the oldest go first', () {
    addTearDown(ShownPictures.clear);
    final quarter = Uint8List(ShownPictures.limit ~/ 4);
    for (var i = 0; i < 4; i++) {
      ShownPictures.keep('$i', quarter);
    }
    // Seen again, so it is the newest.
    expect(ShownPictures.of('0'), same(quarter));
    ShownPictures.keep('4', Uint8List(10));
    expect(ShownPictures.of('1'), isNull);
    expect(ShownPictures.of('0'), isNotNull);
    // Too large to keep at all.
    ShownPictures.keep('big', Uint8List(ShownPictures.limit ~/ 4 + 1));
    expect(ShownPictures.of('big'), isNull);
    ShownPictures.clear();
    expect(ShownPictures.of('0'), isNull);
  });

  test('the bytes of a reply come decoded, other data is left', () {
    final reply = decodeEngineReply('{"data":"AQID","meta":"m"}');
    expect(reply['data'], isA<Uint8List>());
    expect(engineBytes(reply['data']), [1, 2, 3]);
    expect(engineBytes('AQID'), [1, 2, 3]);
    expect(decodeEngineReply('{"data":"not base64!"}')['data'], 'not base64!');
    expect(
      () => decodeEngineReply('{"error":"peer"}'),
      throwsA(isA<EngineFailure>()),
    );
  });
}
