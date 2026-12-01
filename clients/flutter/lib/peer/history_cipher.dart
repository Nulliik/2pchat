import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/services.dart' show MethodChannel;

import 'native_peer_api.dart';

class HistoryCipher {
  const HistoryCipher();

  static const _android = MethodChannel('2pchat/preview_history');

  Future<Uint8List> seal(
    String scope,
    String text, {
    required bool create,
  }) async {
    final bytes = utf8.encode(text);
    try {
      return await _crypt(true, scope, bytes, create: create);
    } finally {
      bytes.fillRange(0, bytes.length, 0);
    }
  }

  Future<String> open(String scope, Uint8List cipher) async {
    final plain = await _crypt(false, scope, cipher);
    try {
      return utf8.decode(plain);
    } finally {
      // Android's channel response is a read-only view owned by the codec.
      if (Platform.isWindows) plain.fillRange(0, plain.length, 0);
    }
  }

  Future<Uint8List> _crypt(
    bool seal,
    String scope,
    Uint8List data, {
    bool create = false,
  }) async {
    if (Platform.isAndroid) {
      final reply = await _android.invokeMethod<Uint8List>(
        seal ? 'seal' : 'open',
        {'scope': scope, 'data': data, if (create) 'create': true},
      );
      return reply ?? (throw const PeerFailure('history'));
    }
    if (Platform.isWindows) {
      final reply = await callPreview({
        'command': seal ? 'historySeal' : 'historyOpen',
        'scope': scope,
        'data': base64Encode(data),
      });
      return base64Decode(reply['data'] as String);
    }
    throw const PeerFailure('history');
  }
}
