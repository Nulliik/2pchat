import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:twopchat_preview/peer/windows/tor_control.dart';

void main() {
  test(
    'owns an ephemeral onion and accepts only a loopback SOCKS endpoint',
    () async {
      final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(server.close);
      final host = 'a' * 56;
      final cookie = List.filled(32, 0x12);
      var socksHost = '127.0.0.1';
      final expected = <String>[
        'AUTHENTICATE ${'12' * 32}',
        'TAKEOWNERSHIP',
        'GETINFO net/listeners/socks',
        'ADD_ONION NEW:ED25519-V3 Flags=DiscardPK Port=48291,127.0.0.1:48291',
        'GETINFO status/bootstrap-phase',
        'GETINFO net/listeners/socks',
      ];
      var step = 0;
      server.listen((socket) {
        socket
            .cast<List<int>>()
            .transform(ascii.decoder)
            .transform(const LineSplitter())
            .listen((command) {
              if (step >= expected.length || command != expected[step++]) {
                socket.write('510 unexpected command\r\n');
                return;
              }
              if (command.startsWith('ADD_ONION ')) {
                socket.write('250-ServiceID=$host\r\n');
              } else if (command.endsWith('net/listeners/socks')) {
                socket.write('250-net/listeners/socks="$socksHost:8000"\r\n');
              } else if (command.endsWith('status/bootstrap-phase')) {
                socket.write(
                  '250-status/bootstrap-phase=WARN BOOTSTRAP PROGRESS=14 REASON=IOERROR\r\n',
                );
              }
              socket.write('250 OK\r\n');
            }, onDone: socket.destroy);
      });
      final control = await TorControl.connect(server.port, cookie);
      addTearDown(control.close);
      expect(await control.socksAddress(), '127.0.0.1:8000');
      expect(await control.publish(48291), host);
      expect(await control.bootstrap(), (progress: 14, issue: 'handshake'));
      socksHost = '192.0.2.1';
      await expectLater(control.socksAddress(), throwsFormatException);
      expect(step, expected.length);
    },
  );

  test('publishes a stored key only under its own onion name', () async {
    final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(server.close);
    final host = 'b' * 56;
    final key = '${'A' * 86}==';
    final commands = <String>[];
    server.listen((socket) {
      socket
          .cast<List<int>>()
          .transform(ascii.decoder)
          .transform(const LineSplitter())
          .listen((command) {
            commands.add(command);
            if (command.startsWith('ADD_ONION ')) {
              socket.write('250-ServiceID=$host\r\n');
            }
            socket.write('250 OK\r\n');
          }, onDone: socket.destroy);
    });
    final control = await TorControl.connect(
      server.port,
      List.filled(32, 0x12),
    );
    addTearDown(control.close);
    expect(
      await control.publish(48291, key: key, host: '$host.onion'),
      host,
    );
    expect(
      commands.last,
      'ADD_ONION ED25519-V3:$key Port=48291,127.0.0.1:48291',
    );
    await expectLater(
      control.publish(48291, key: key, host: '${'c' * 56}.onion'),
      throwsFormatException,
    );
    final sent = commands.length;
    await expectLater(
      control.publish(48291, key: 'x\r\nSIGNAL HALT', host: '$host.onion'),
      throwsFormatException,
    );
    expect(commands.length, sent);
  });
}
