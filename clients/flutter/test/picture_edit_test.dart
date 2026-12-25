import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:twopchat_preview/l10n/app_localizations.dart';
import 'package:twopchat_preview/pictures/picture_edit.dart';
import 'package:twopchat_preview/pictures/picture_editor.dart';

const _red = Color(0xFFFF0000);
const _blue = Color(0xFF0000FF);

/// Red on the left half, blue on the right one.
Future<ui.Image> _picture({int width = 80, int height = 40}) async {
  final recorder = ui.PictureRecorder();
  ui.Canvas(recorder)
    ..drawRect(
      Rect.fromLTWH(0, 0, width / 2, height.toDouble()),
      Paint()..color = _red,
    )
    ..drawRect(
      Rect.fromLTWH(width / 2, 0, width / 2, height.toDouble()),
      Paint()..color = _blue,
    );
  return recorder.endRecording().toImage(width, height);
}

Future<(ui.Image, Color Function(int, int))> _read(Uint8List png) async {
  final image = (await decodePicture(png))!;
  final data = (await image.toByteData())!;
  return (
    image,
    (int x, int y) {
      final at = (y * image.width + x) * 4;
      return Color.fromARGB(
        data.getUint8(at + 3),
        data.getUint8(at),
        data.getUint8(at + 1),
        data.getUint8(at + 2),
      );
    },
  );
}

void main() {
  testWidgets('turning, cropping and drawing give the right pixels', (
    tester,
  ) async {
    await tester.runAsync(() async {
      final image = await _picture();

      final turned = const PictureEdit().turned(image);
      var (result, at) = await _read(await turned.render(image, 1000));
      expect((result.width, result.height), (40, 80));
      expect(at(20, 10), _red);
      expect(at(20, 70), _blue);

      // A crop of the right half keeps blue only, and stays itself when turned.
      const right = PictureEdit(crop: Rect.fromLTRB(.5, 0, 1, 1));
      for (final edit in [right, right.turned(image)]) {
        (result, at) = await _read(await edit.render(image, 1000));
        expect((result.width, result.height), (40, 40));
        expect(at(5, 5), _blue);
        expect(at(35, 35), _blue);
      }

      // A line is where it was drawn, also after a turn.
      const drawn = PictureEdit(
        strokes: [
          (
            points: [Offset(.25, .1), Offset(.25, .9)],
            color: Color(0xFFFFFFFF),
            width: .1,
          ),
        ],
      );
      (result, at) = await _read(await drawn.render(image, 1000));
      expect(at(20, 20), const Color(0xFFFFFFFF));
      expect(at(5, 20), _red);
      (result, at) = await _read(await drawn.turned(image).render(image, 1000));
      expect(at(20, 20), const Color(0xFFFFFFFF));
      expect(at(20, 5), _red);

      // Four turns change nothing.
      var edit = drawn;
      for (var i = 0; i < 4; i++) {
        edit = edit.turned(image);
      }
      expect(edit.turns, 0);
      expect(edit.strokes.single.width, closeTo(.1, 1e-9));
      expect(edit.strokes.single.points.first.dx, closeTo(.25, 1e-9));

      (result, at) = await _read(await const PictureEdit().render(image, 20));
      expect((result.width, result.height), (20, 10));
      final square = const PictureEdit().cropOf(image, 1);
      expect(square, const Rect.fromLTRB(.25, 0, .75, 1));
    });
  });

  testWidgets('the editor crops, draws, undoes and returns the result', (
    tester,
  ) async {
    final image = (await tester.runAsync(_picture))!;
    PictureEditorResult? result;
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () async => result = await Navigator.push(
              context,
              MaterialPageRoute(
                builder: (_) =>
                    PictureEditor(image: image, mayKeepOriginal: true),
              ),
            ),
            child: const Text('open'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    final original = find.byKey(const ValueKey('editor-original'));
    expect(tester.widget<TextButton>(original).enabled, isTrue);

    final picture = find.byKey(const ValueKey('editor-picture'));
    await tester.tap(find.byKey(const ValueKey('editor-draw')));
    await tester.pump();
    await tester.drag(picture, const Offset(40, 20));
    await tester.drag(picture, const Offset(-40, 20));
    await tester.pump();
    expect(tester.widget<TextButton>(original).enabled, isFalse);
    await tester.tap(find.byKey(const ValueKey('editor-undo')));
    await tester.tap(find.byKey(const ValueKey('editor-draw')));
    await tester.pump();
    await tester.tap(find.text('1:1'));
    await tester.tap(find.byKey(const ValueKey('editor-turn')));
    await tester.tap(find.byKey(const ValueKey('editor-quality')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('editor-done')));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(result!.high, isTrue);
    expect(result!.original, isFalse);
    expect(result!.edit.turns, 1);
    expect(result!.edit.strokes, hasLength(1));
    expect(result!.edit.crop, const Rect.fromLTRB(0, .25, 1, .75));
  });

  testWidgets('the view-once switch sits in the caption only when asked', (
    tester,
  ) async {
    Future<PictureEditorResult?> open({bool? oneTime}) async {
      final image = (await tester.runAsync(_picture))!;
      PictureEditorResult? result;
      await tester.pumpWidget(
        MaterialApp(
          key: UniqueKey(),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Builder(
            builder: (context) => TextButton(
              onPressed: () async => result = await Navigator.push(
                context,
                MaterialPageRoute(
                  builder: (_) => PictureEditor(
                    image: image,
                    mayKeepOriginal: true,
                    oneTime: oneTime,
                  ),
                ),
              ),
              child: const Text('open'),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      final toggle = find.byKey(const ValueKey('editor-one-time'));
      if (oneTime == null) {
        expect(toggle, findsNothing);
      } else {
        expect(
          find.descendant(
            of: find.byKey(const ValueKey('editor-caption')),
            matching: toggle,
          ),
          findsOneWidget,
        );
        await tester.tap(toggle);
        await tester.pump();
      }
      await tester.tap(find.byKey(const ValueKey('editor-done')));
      await tester.pumpAndSettle();
      return result;
    }

    expect((await open())!.oneTime, isFalse);
    expect((await open(oneTime: false))!.oneTime, isTrue);
    expect((await open(oneTime: true))!.oneTime, isFalse);
  });
}
