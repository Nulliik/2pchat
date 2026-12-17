import 'package:flutter_test/flutter_test.dart';
import 'package:twopchat_preview/messenger/album_message.dart';
import 'package:twopchat_preview/peer/peer_message_store.dart';

PeerMessage _message(
  int sequence, {
  String? album,
  int index = 0,
  bool outgoing = false,
}) => (
  sequence: sequence,
  id: '$sequence',
  text: 'x',
  outgoing: outgoing,
  delivered: false,
  read: false,
  edited: false,
  reply: null,
  reactions: const [],
  file: album == null
      ? null
      : (
          meta: '',
          name: 'f$index',
          label: '',
          size: 1,
          oneTime: false,
          album: (id: album, index: index, count: 3),
          state: FileState.ready,
        ),
  notice: false,
  oneTime: false,
  time: DateTime(2026),
);

void main() {
  test('parts of an album that stand together are shown together', () {
    final list = [
      _message(9),
      _message(8, album: 'a', index: 2),
      _message(7, album: 'a', index: 0),
      _message(6, album: 'a', index: 1),
      _message(5, album: 'b', index: 1),
      _message(4),
      _message(3, album: 'b', index: 0),
      _message(2, album: 'b', index: 0, outgoing: true),
    ];
    expect(albumAt(list, 0), isNull);
    expect(albumAt(list, 1)!.map((m) => m.file!.album!.index), [0, 1, 2]);
    expect(albumAt(list, 2), isEmpty);
    expect(albumAt(list, 3), isEmpty);
    expect(albumAt(list, 4)!.map((m) => m.sequence), [5]);
    expect(albumAt(list, 5), isNull);
    expect(albumAt(list, 6)!.map((m) => m.sequence), [3]);
    expect(albumAt(list, 7)!.map((m) => m.sequence), [2]);
  });
}
