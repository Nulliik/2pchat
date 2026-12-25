import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path/path.dart' as path;
import 'package:twopchat_preview/peer/windows/windows_mesh_route.dart';

/// The first reply of a SOCKS5 proxy to a greeting offering [method].
Future<List<int>> _greet(String address, int method) async {
  final parts = address.split(':');
  final socket = await Socket.connect('127.0.0.1', int.parse(parts.last));
  try {
    final replies = StreamIterator(socket);
    socket.add([5, 1, method]);
    await socket.flush();
    if (!await replies.moveNext().timeout(const Duration(seconds: 5))) {
      return const [];
    }
    return replies.current;
  } finally {
    socket.destroy();
  }
}

/// Whether the proxy takes user "2pchat" with [password].
Future<bool> _login(String address, String password) async {
  final parts = address.split(':');
  final socket = await Socket.connect('127.0.0.1', int.parse(parts.last));
  final received = BytesBuilder();
  final done = Completer<void>();
  socket.listen(
    (data) {
      received.add(data);
      if (received.length >= 4 && !done.isCompleted) done.complete();
    },
    onDone: () {
      if (!done.isCompleted) done.complete();
    },
  );
  try {
    socket.add([5, 1, 2]);
    socket.add([
      1,
      6,
      ...'2pchat'.codeUnits,
      password.length,
      ...password.codeUnits,
    ]);
    await socket.flush();
    await done.future.timeout(const Duration(seconds: 5));
    final reply = received.toBytes();
    return reply.length >= 4 && reply[1] == 2 && reply[2] == 1 && reply[3] == 0;
  } finally {
    socket.destroy();
  }
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('the Yggdrasil proxy lets in only the holder of its secret', (
    _,
  ) async {
    final listener = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(listener.close);
    final route = await WindowsMeshRoute.open(
      path.dirname(Platform.resolvedExecutable),
      listener.port,
      '',
    );
    addTearDown(route.close);
    final proxy = route.state.proxy;
    final relay = route.state.udpRelay;
    final match = RegExp(r'^2pchat:([0-9a-f]{32})@(127\.0\.0\.1:[0-9]+)$')
        .firstMatch(proxy);
    expect(match, isNotNull, reason: proxy);
    expect(relay, matches(RegExp(r'^[0-9a-f]{32}@127\.0\.0\.1:[0-9]+$')));
    final address = match![2]!;
    final secret = match[1]!;

    // Another program, without the secret.
    expect(await _greet(address, 0), [5, 255]);
    expect(await _login(address, 'f' * 32), isFalse);
    // The engine, with it.
    expect(await _login(address, secret), isTrue);
  }, skip: !Platform.isWindows);
}
