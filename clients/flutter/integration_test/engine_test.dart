import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:twopchat_preview/engine/engine_service.dart';
import 'package:twopchat_preview/peer/native_peer_api.dart';
import 'package:twopchat_preview/peer/peer_routes.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  // The persistent engine and the existing preview node live in one process
  // and talk over loopback, which also checks wire compatibility.
  testWidgets(
    'engine pushes presence, messages and receipts without polling',
    (_) async {
      final directory = await Directory.systemTemp.createTemp('2pchat-engine-');
      final engine = await EngineService.open(directory.path);
      addTearDown(() async {
        await engine.close();
        await directory.delete(recursive: true);
      });
      final port = await engine.startRoute(PeerRoute.direct);

      final node = await callPreview({'command': 'open', 'route': 'direct'});
      final token = node['token'];
      final nodeFingerprint = node['fingerprint'] as String;
      addTearDown(() => callPreview({'command': 'close', 'token': token}));

      await engine.allowPairing(nodeFingerprint);
      await callPreview({
        'command': 'pin',
        'token': token,
        'peer': engine.fingerprint,
      });

      final online = Completer<void>();
      void watch() {
        if (engine.peer(nodeFingerprint)?.presence == PeerPresence.online &&
            !online.isCompleted) {
          online.complete();
        }
      }

      engine.addListener(watch);
      addTearDown(() => engine.removeListener(watch));
      final incoming = engine.messages.whereType<IncomingMessage>().first;

      await callPreview({
        'command': 'dial',
        'token': token,
        'endpoint': '127.0.0.1:$port',
        'proxy': '',
      });
      await online.future.timeout(const Duration(seconds: 10));

      final id = 'd' * 32;
      await callPreview({
        'command': 'deliver',
        'token': token,
        'id': id,
        'text': 'from preview node',
      });
      final message = await incoming.timeout(const Duration(seconds: 10));
      expect(message.peer, nodeFingerprint);
      expect(message.id, id);
      expect(message.text, 'from preview node');

      await engine.sendReceipt(nodeFingerprint, id);
      final deadline = DateTime.now().add(const Duration(seconds: 10));
      var receipt = false;
      while (!receipt && DateTime.now().isBefore(deadline)) {
        final status = (await callPreview({
          'command': 'poll',
          'token': token,
        }))['status'] as Map;
        receipt = (status['delivery'] as List? ?? const []).any(
          (frame) => frame['id'] == id && frame['text'] == null,
        );
        if (!receipt) await Future<void>.delayed(const Duration(milliseconds: 100));
      }
      expect(receipt, isTrue);

      await callPreview({'command': 'close', 'token': token});
      final deadlineOffline = DateTime.now().add(const Duration(seconds: 10));
      while (engine.peer(nodeFingerprint)?.presence == PeerPresence.online &&
          DateTime.now().isBefore(deadlineOffline)) {
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
      expect(engine.peer(nodeFingerprint)?.presence, PeerPresence.offline);
    },
    skip: !Platform.isWindows,
  );
}

extension<T> on Stream<T> {
  Stream<S> whereType<S>() => where((event) => event is S).cast<S>();
}
