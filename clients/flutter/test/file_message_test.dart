import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:twopchat_preview/l10n/app_localizations.dart';
import 'package:twopchat_preview/messenger/file_message.dart';
import 'package:twopchat_preview/messenger/one_time_picture.dart';
import 'package:twopchat_preview/peer/peer_message_store.dart';

// A 1x1 PNG.
final _picture = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==',
);

Widget _app(Widget child) => MaterialApp(
  locale: const Locale('en'),
  supportedLocales: AppLocalizations.supportedLocales,
  localizationsDelegates: const [
    AppLocalizations.delegate,
    ...GlobalMaterialLocalizations.delegates,
  ],
  home: Scaffold(body: child),
);

PeerFile _file(FileState state, {bool oneTime = false}) => (
  meta: '{}',
  name: 'clip.mp4',
  label: '',
  size: 1000,
  oneTime: oneTime,
  album: null,
  state: state,
);

Widget _message(
  FileState state, {
  double? progress,
  Uint8List? preview,
  VoidCallback? onAccept,
  bool oneTime = false,
}) => _app(
  FileMessage(
    file: _file(state, oneTime: oneTime),
    outgoing: false,
    online: true,
    progress: progress,
    preview: () async => preview,
    onAccept: onAccept ?? () {},
    onCancel: () {},
    onSave: () {},
  ),
);

void main() {
  testWidgets('an open view-once picture has the whole width', (tester) async {
    for (final caption in ['', 'at the lake']) {
      await tester.pumpWidget(
        _app(
          // Tight, as from showDialog.
          SizedBox.expand(
            child: OneTimePicture(bytes: _picture, caption: caption),
          ),
        ),
      );
      final area = tester.getSize(find.byType(InteractiveViewer));
      expect(area.width, 800);
      expect(area.height, greaterThan(400));
    }
  });

  testWidgets('an open view-once picture shows its caption', (tester) async {
    await tester.pumpWidget(
      _app(OneTimePicture(bytes: _picture, caption: 'at the lake')),
    );
    expect(find.text('at the lake'), findsOneWidget);
    await tester.pumpWidget(_app(OneTimePicture(bytes: _picture, caption: '')));
    expect(find.byKey(const ValueKey('one-time-caption')), findsNothing);
  });

  testWidgets('an offered file shows its preview with a button that accepts '
      'it', (tester) async {
    var accepted = 0;
    await tester.pumpWidget(
      _message(
        FileState.offered,
        preview: _picture,
        onAccept: () => accepted++,
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byType(Image), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('preview-accept')));
    expect(accepted, 1);
    expect(find.byType(LinearProgressIndicator), findsNothing);
  });

  testWidgets('an arriving file fills a ring in the middle of its preview', (
    tester,
  ) async {
    await tester.pumpWidget(
      _message(FileState.receiving, progress: 0.4, preview: _picture),
    );
    await tester.pump();
    final ring = tester.widget<CircularProgressIndicator>(
      find.byKey(const ValueKey('preview-progress')),
    );
    expect(ring.value, 0.4);
    expect(
      tester.getCenter(find.byKey(const ValueKey('preview-progress'))),
      tester.getCenter(find.byType(Image)),
    );
    expect(find.byType(LinearProgressIndicator), findsNothing);
    expect(find.byKey(const ValueKey('preview-accept')), findsNothing);
  });

  testWidgets('without a preview the progress is a bar as before', (
    tester,
  ) async {
    await tester.pumpWidget(_message(FileState.receiving, progress: 0.4));
    await tester.pump();
    expect(find.byType(Image), findsNothing);
    final bar = tester.widget<LinearProgressIndicator>(
      find.byType(LinearProgressIndicator),
    );
    expect(bar.value, 0.4);
    // Offered without one: nothing in place of the picture.
    await tester.pumpWidget(_message(FileState.offered));
    await tester.pump();
    expect(find.byKey(const ValueKey('preview-accept')), findsNothing);
    expect(find.byType(LinearProgressIndicator), findsNothing);
  });

  testWidgets('an arriving one-time file shows how much of its size arrived', (
    tester,
  ) async {
    await tester.pumpWidget(
      _message(
        FileState.receiving,
        progress: 0.4,
        preview: _picture,
        oneTime: true,
      ),
    );
    await tester.pump();
    // Its preview stays hidden, so the bar and the sizes tell the progress.
    expect(find.byType(Image), findsNothing);
    final bar = tester.widget<LinearProgressIndicator>(
      find.byType(LinearProgressIndicator),
    );
    expect(bar.value, 0.4);
    expect(find.textContaining('400 B / 1000 B'), findsOneWidget);
  });

  test('the size line counts what arrived while it is known', () {
    expect(fileProgressText(1000, null), '1000 B');
    expect(fileProgressText(10 << 20, 0.25), '2.5 MiB / 10.0 MiB');
    expect(fileProgressText(1000, 1.5), '1000 B / 1000 B');
  });

  testWidgets('a one-time file offers viewing and cannot be saved', (
    tester,
  ) async {
    var opened = 0;
    await tester.pumpWidget(
      _app(
        FileMessage(
          file: _file(FileState.ready, oneTime: true),
          outgoing: false,
          online: true,
          progress: null,
          onAccept: () {},
          onCancel: () {},
          onSave: () {},
          onOpenOneTime: () => opened++,
        ),
      ),
    );
    expect(find.byKey(const ValueKey('one-time-open')), findsOneWidget);
    expect(find.text('Save file'), findsNothing);
    await tester.tap(find.byKey(const ValueKey('one-time-open')));
    expect(opened, 1);

    await tester.pumpWidget(
      _app(
        FileMessage(
          file: _file(FileState.viewed, oneTime: true),
          outgoing: false,
          online: true,
          progress: null,
          onAccept: () {},
          onCancel: () {},
          onSave: () {},
        ),
      ),
    );
    expect(find.byKey(const ValueKey('one-time-open')), findsNothing);
    expect(find.text('Deleted'), findsOneWidget);
  });

  testWidgets('an outgoing one-time file has a blurred local preview', (
    tester,
  ) async {
    var opened = 0;
    await tester.pumpWidget(
      _app(
        FileMessage(
          file: _file(FileState.waiting, oneTime: true),
          outgoing: true,
          online: true,
          progress: null,
          preview: () async => _picture,
          onAccept: () {},
          onCancel: () {},
          onSave: () {},
          onOpenOneTime: () => opened++,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byType(ImageFiltered), findsOneWidget);
    expect(find.byKey(const ValueKey('one-time-open')), findsOneWidget);
    expect(find.text('Save file'), findsNothing);
    await tester.tap(
      find
          .ancestor(
            of: find.byType(ImageFiltered),
            matching: find.byType(InkWell),
          )
          .first,
    );
    expect(opened, 1);
  });

  testWidgets('a one-time offer never shows the sender preview', (
    tester,
  ) async {
    await tester.pumpWidget(
      _app(
        FileMessage(
          file: _file(FileState.offered, oneTime: true),
          outgoing: false,
          online: true,
          progress: null,
          preview: () async => _picture,
          onAccept: () {},
          onCancel: () {},
          onSave: () {},
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byType(Image), findsNothing);
  });
}
