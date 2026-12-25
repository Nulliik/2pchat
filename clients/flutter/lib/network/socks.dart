import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

final _hostName = RegExp(
  r'^[A-Za-z0-9]([A-Za-z0-9-]*[A-Za-z0-9])?'
  r'(\.[A-Za-z0-9]([A-Za-z0-9-]*[A-Za-z0-9])?)*$',
);

/// The host and port of a SOCKS5 proxy, or null if [text] is not one. The
/// engine checks it again.
({String host, int port})? parseProxy(String text) {
  final colon = text.lastIndexOf(':');
  if (colon < 1) return null;
  final port = int.tryParse(text.substring(colon + 1));
  var host = text.substring(0, colon);
  if (port == null ||
      port < 1 ||
      port > 65535 ||
      '$port' != text.substring(colon + 1)) {
    return null;
  }
  if (host.startsWith('[') && host.endsWith(']')) {
    host = host.substring(1, host.length - 1);
    final address = InternetAddress.tryParse(host);
    return address?.type == InternetAddressType.IPv6 &&
            !host.contains('%') &&
            !address!.isMulticast &&
            address.rawAddress.any((byte) => byte != 0)
        ? (host: host, port: port)
        : null;
  }
  final address = InternetAddress.tryParse(host);
  if (address != null) {
    return address.type == InternetAddressType.IPv4 &&
            !address.isMulticast &&
            host != '0.0.0.0'
        ? (host: host, port: port)
        : null;
  }
  return host.length <= 253 &&
          _hostName.hasMatch(host) &&
          host.contains(RegExp('[A-Za-z-]'))
      ? (host: host, port: port)
      : null;
}

/// Asks a SOCKS5 proxy to connect to [host], or only whether it answers.
/// Throws unless it does.
Future<void> askProxy(
  String proxy, {
  String? host,
  int port = 0,
  Duration timeout = const Duration(seconds: 6),
}) async {
  final at = parseProxy(proxy)!;
  final socket = await Socket.connect(at.host, at.port, timeout: timeout);
  final input = StreamIterator(socket);
  final pending = BytesBuilder();
  Future<Uint8List> read(int count) async {
    while (pending.length < count) {
      if (!await input.moveNext().timeout(timeout)) {
        throw const SocketException('Closed');
      }
      pending.add(input.current);
    }
    final all = pending.takeBytes();
    pending.add(all.sublist(count));
    return all.sublist(0, count);
  }

  try {
    socket.add([5, 1, 0]);
    final greeting = await read(2);
    if (greeting[0] != 5 || greeting[1] != 0) {
      throw const SocketException('Not a SOCKS5 proxy');
    }
    if (host == null) return;
    final name = InternetAddress.tryParse(host);
    final target = name?.rawAddress ?? utf8.encode(host);
    socket.add([
      5, 1, 0, //
      if (name == null) ...[3, target.length] else name.rawAddress.length == 4 ? 1 : 4,
      ...target,
      port >> 8,
      port & 0xff,
    ]);
    final reply = await read(2);
    if (reply[1] != 0) throw const SocketException('Refused');
  } finally {
    socket.destroy();
    await input.cancel();
  }
}
