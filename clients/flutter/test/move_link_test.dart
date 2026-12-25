import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:twopchat_preview/profile/backup/move_link.dart';

const _here = ['127.0.0.1'];

Matcher _fails(MoveProblem problem) =>
    throwsA(isA<MoveFailure>().having((e) => e.problem, 'problem', problem));

Future<(MoveLink, MoveLink)> _pair() async {
  final host = await MoveHost.start(MoveRole.send, _here);
  final guest = await joinMove(MoveCode.parse('${host.code}')!);
  return (await host.link, guest);
}

void main() {
  late Directory folder;
  setUp(() async => folder = await Directory.systemTemp.createTemp('move-'));
  tearDown(() => folder.delete(recursive: true));
  File file(String name) => File('${folder.path}/$name');

  test('a code says how to reach the device', () async {
    final host = await MoveHost.start(MoveRole.receive, [
      '10.0.0.2',
      'fd00::1',
    ]);
    final code = MoveCode.parse(' ${host.code}\n')!;
    expect(code.role, MoveRole.receive);
    expect(code.key, host.code.key);
    expect(code.port, host.code.port);
    expect(code.addresses, ['10.0.0.2', 'fd00::1']);
    host.close();
    await expectLater(host.link, _fails(MoveProblem.broken));
    for (final bad in [
      '',
      'twopchat://invite/v3',
      '${host.code}/more',
      '${host.code}'.replaceFirst('/1/', '/2/'),
      '${host.code}'.replaceFirst('10.0.0.2', 'example.com'),
      '${host.code}'.replaceFirst('receive', 'other'),
    ]) {
      expect(MoveCode.parse(bad), isNull, reason: bad);
    }
    await expectLater(
      MoveHost.start(MoveRole.send, []),
      _fails(MoveProblem.offline),
    );
  });

  test('the profile arrives and the old device is off first', () async {
    final (sender, receiver) = await _pair();
    expect(sender.check, matches(RegExp(r'^\d{6}$')));
    expect(receiver.check, sender.check);
    final content = Uint8List.fromList(
      List.generate(3 << 20, (_) => Random().nextInt(256)),
    );
    final steps = <String>[];
    var sent = 0, received = 0;
    final result = receiver.receiveProfile<String>(
      file: file('in'),
      check: (path, password) async {
        steps.add('checked');
        expect(await File(path).readAsBytes(), content);
        return password;
      },
      discard: (_) async => fail('discarded'),
      onProgress: (done, _) => received = done,
    );
    late String password;
    await sender.sendProfile(
      file: file('out'),
      write: (target, secret) async {
        password = secret;
        await File(target).writeAsBytes(content);
      },
      switchOff: () async {
        await Future<void>.delayed(const Duration(milliseconds: 200));
        steps.add('off');
      },
      onProgress: (done, _) => sent = done,
    );
    expect(await result, password);
    steps.add('used');
    expect(steps, ['checked', 'off', 'used']);
    expect((sent, received), (content.length, content.length));
    expect(await file('out').exists(), isFalse);
  });

  test('the old device stays on if the profile does not open', () async {
    final (sender, receiver) = await _pair();
    final result = expectLater(
      receiver.receiveProfile<String>(
        file: file('in'),
        check: (_, _) => throw const FormatException(),
        discard: (_) async {},
      ),
      throwsFormatException,
    );
    await expectLater(
      sender.sendProfile(
        file: file('out'),
        write: (target, _) => File(target).writeAsString('something'),
        switchOff: () async => fail('switched off'),
      ),
      _fails(MoveProblem.broken),
    );
    await result;
    expect(folder.listSync(), isEmpty);
  });

  test('the new device does not use it unless the old one is off', () async {
    final (sender, receiver) = await _pair();
    var discarded = false;
    final result = expectLater(
      receiver.receiveProfile<String>(
        file: file('in'),
        check: (_, _) async => 'opened',
        discard: (_) async => discarded = true,
      ),
      _fails(MoveProblem.broken),
    );
    await expectLater(
      sender.sendProfile(
        file: file('out'),
        write: (target, _) => File(target).writeAsString('something'),
        switchOff: () => throw const FileSystemException('full'),
      ),
      throwsA(isA<FileSystemException>()),
    );
    sender.close();
    await result;
    expect(discarded, isTrue);
    expect(folder.listSync(), isEmpty);
  });

  test('a stranger gets nothing and does not end the wait', () async {
    final host = await MoveHost.start(MoveRole.send, _here);
    final wrong = MoveCode(
      role: MoveRole.send,
      key: Uint8List(32),
      port: host.code.port,
      addresses: _here,
    );
    await expectLater(joinMove(wrong), _fails(MoveProblem.unreachable));
    final silent = await Socket.connect('127.0.0.1', host.code.port);
    final noise = await Socket.connect('127.0.0.1', host.code.port);
    noise.add(List.filled(100, 255));
    final guest = await joinMove(host.code);
    expect((await host.link).check, guest.check);
    guest.close();
    silent.destroy();
    noise.destroy();
  });

  test('one connection is used of several addresses', () async {
    final host = await MoveHost.start(MoveRole.send, [
      '127.0.0.1',
      '127.0.0.2',
      '127.0.0.3',
    ]);
    final guest = await joinMove(host.code);
    expect((await host.link).check, guest.check);
    guest.close();
  });

  test('both devices are told why they do not fit', () async {
    final host = await MoveHost.start(MoveRole.send, _here);
    final same = MoveCode(
      role: MoveRole.receive,
      key: host.code.key,
      port: host.code.port,
      addresses: _here,
    );
    final told = expectLater(host.link, _fails(MoveProblem.role));
    await expectLater(joinMove(same), _fails(MoveProblem.role));
    await told;

    final newer = await MoveHost.start(
      MoveRole.send,
      _here,
      layouts: {'db': 3},
    );
    final also = expectLater(newer.link, _fails(MoveProblem.newer));
    await expectLater(
      joinMove(newer.code, layouts: {'db': 2}),
      _fails(MoveProblem.newer),
    );
    await also;

    // An older profile is brought up to date.
    final older = await MoveHost.start(
      MoveRole.send,
      _here,
      layouts: {'db': 2},
    );
    (await joinMove(older.code, layouts: {'db': 3})).close();
  });
}
