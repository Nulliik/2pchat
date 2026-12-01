import 'dart:async';
import 'dart:convert';
import 'dart:io';

class TorControl {
  TorControl._(this._socket)
    : _lines = StreamIterator(
        _socket
            .cast<List<int>>()
            .transform(ascii.decoder)
            .transform(const LineSplitter()),
      );

  final Socket _socket;
  final StreamIterator<String> _lines;
  static const _deadline = Duration(seconds: 3);
  bool _closed = false;

  static Future<TorControl> connect(int port, List<int> cookie) async {
    if (cookie.length != 32) {
      throw const FormatException('Invalid Tor cookie size');
    }
    final socket = await Socket.connect(
      InternetAddress.loopbackIPv4,
      port,
      timeout: _deadline,
    );
    final control = TorControl._(socket);
    try {
      final hex = cookie
          .map((byte) => byte.toRadixString(16).padLeft(2, '0'))
          .join();
      await control._command('AUTHENTICATE $hex');
      await control._command('TAKEOWNERSHIP');
      return control;
    } catch (_) {
      await control.close();
      rethrow;
    }
  }

  Future<String> socksAddress() async {
    final response = await _command('GETINFO net/listeners/socks');
    final match = RegExp(r'"(127\.0\.0\.1:([0-9]{1,5}))"')
        .firstMatch(response.join(' '));
    final port = match == null ? 0 : int.parse(match[2]!);
    if (port < 1 || port > 65535) {
      throw const FormatException('Missing loopback Tor SOCKS listener');
    }
    return match![1]!;
  }

  /// Publishes an onion service. [key] is a Base64 expanded Ed25519 secret key
  /// with its [host] name; without it Tor creates a service that ends with it.
  Future<String> publish(int port, {String? key, String? host}) async {
    if (port < 1 || port > 65535) {
      throw const FormatException('Invalid onion port');
    }
    if (key != null && !RegExp(r'^[A-Za-z0-9+/]{86}==$').hasMatch(key)) {
      throw const FormatException('Invalid onion key');
    }
    final service = key == null
        ? 'NEW:ED25519-V3 Flags=DiscardPK'
        : 'ED25519-V3:$key';
    final response = await _command(
      'ADD_ONION $service Port=$port,127.0.0.1:$port',
    );
    final reply = RegExp(r'^ServiceID=([a-z2-7]{56})$')
        .firstMatch(response.firstOrNull ?? '');
    if (reply == null || key != null && '${reply[1]}.onion' != host) {
      throw const FormatException('Invalid Tor onion address');
    }
    return reply[1]!;
  }

  Future<({int progress, String? issue})> bootstrap() async {
    final response = (await _command('GETINFO status/bootstrap-phase'))
        .join(' ');
    final progress = RegExp(r'\bPROGRESS=([0-9]{1,3})\b').firstMatch(response);
    if (progress == null) {
      throw const FormatException('Tor omitted bootstrap progress');
    }
    final reason = RegExp(r'\bREASON=([A-Z0-9_]+)\b').firstMatch(response)?[1];
    return (
      progress: int.parse(progress[1]!).clamp(0, 100),
      issue: switch (reason) {
        null => null,
        'TIMEOUT' => 'timeout',
        'CONNECTREFUSED' => 'refused',
        'NOROUTE' || 'NETUNREACHABLE' => 'network',
        'TLS_ERROR' || 'IOERROR' => 'handshake',
        'CLOCK_SKEW' => 'clock',
        _ => 'bootstrap',
      },
    );
  }

  Future<List<String>> _command(String command) async {
    _socket.write('$command\r\n');
    await _socket.flush().timeout(_deadline);
    final reply = <String>[];
    for (var lineCount = 0; lineCount < 12; lineCount++) {
      if (!await _lines.moveNext().timeout(_deadline)) break;
      final line = _lines.current;
      if (line.startsWith('250-')) {
        reply.add(line.substring(4));
      } else if (line == '250 OK') {
        return reply;
      } else {
        break;
      }
    }
    throw const FormatException('Tor command rejected');
  }

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    _socket.destroy();
    await _lines.cancel();
  }
}
