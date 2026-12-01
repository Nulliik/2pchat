import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

typedef NearbyPeer = ({String code, String endpoint});

class LanDiscovery {
  LanDiscovery._(
    this._socket,
    this.code,
    this._port,
    this._onChange,
    this._onStopped,
  );

  static final _group = InternetAddress('239.255.54.21');
  static const _discoveryPort = 42172;
  static const _version = '2pchat-lan/2';
  static const _codeLength = 12;
  static const _interval = Duration(seconds: 2);
  static const _candidateLifetime = Duration(seconds: 10);
  static const _scanLifetime = Duration(seconds: 90);
  static const _maxPeers = 32;
  static const _minPacket = _version.length + 1 + 1 + 1 + _codeLength;
  static final _wirePattern = RegExp(r'^[0-9]{1,5} [0-9a-f]{12}$');

  final RawDatagramSocket _socket;
  final String code;
  final int _port;
  final void Function(List<NearbyPeer>) _onChange;
  final void Function(bool failed) _onStopped;
  final _clock = Stopwatch();
  final _seen = <String, ({NearbyPeer peer, Duration lastSeen})>{};
  late final Timer _timer;
  late final StreamSubscription<RawSocketEvent> _events;
  bool _closed = false;

  static Future<LanDiscovery> start({
    required int port,
    required void Function(List<NearbyPeer>) onChange,
    required void Function(bool failed) onStopped,
  }) async {
    final random = Random.secure();
    final code = List.generate(_codeLength ~/ 4, (_) {
      return random.nextInt(65536).toRadixString(16).padLeft(4, '0');
    }).join();
    final socket = await RawDatagramSocket.bind(
      InternetAddress.anyIPv4,
      _discoveryPort,
    );
    try {
      socket
        ..writeEventsEnabled = false
        ..multicastHops = 1
        ..multicastLoopback = true
        ..joinMulticast(_group);
    } catch (_) {
      socket.close();
      rethrow;
    }
    return LanDiscovery._(socket, code, port, onChange, onStopped).._start();
  }

  void _start() {
    final packet = ascii.encode('$_version $_port $code');
    _events = _socket.listen(
      _handleEvent,
      onError: (Object _) => _finish(failed: true),
      onDone: () => _finish(failed: true),
    );
    _clock.start();
    _timer = Timer.periodic(_interval, (_) {
      if (_clock.elapsed >= _scanLifetime) {
        _finish(failed: false);
        return;
      }
      final count = _seen.length;
      _seen.removeWhere(
        (_, entry) => _clock.elapsed - entry.lastSeen >= _candidateLifetime,
      );
      if (count != _seen.length) _publish();
      try {
        _socket.send(packet, _group, _discoveryPort);
      } on SocketException {
        _finish(failed: true);
      }
    });
  }

  void _handleEvent(RawSocketEvent event) {
    if (event != RawSocketEvent.read || _closed) return;
    final packet = _socket.receive();
    if (packet == null) return;
    final peer = _decode(packet);
    if (peer == null || peer.code == code) return;
    final previous = _seen[peer.code];
    if (previous == null && _seen.length == _maxPeers) return;
    if (previous != null && previous.peer != peer) return;
    _seen[peer.code] = (peer: peer, lastSeen: _clock.elapsed);
    if (previous == null) _publish();
  }

  static NearbyPeer? _decode(Datagram packet) {
    if (packet.data.length < _minPacket ||
        packet.data.length > _minPacket + 4 ||
        !_isLocal(packet.address)) {
      return null;
    }
    final contents = ascii.decode(packet.data, allowInvalid: true);
    if (!contents.startsWith('$_version ')) return null;
    final body = contents.substring(_version.length + 1);
    final match = _wirePattern.firstMatch(body);
    if (match == null || match.end != body.length) return null;
    final [portText, code] = body.split(' ');
    final port = int.parse(portText);
    if (port == 0 || port > 65535 || port.toString() != portText) {
      return null;
    }
    return (code: code, endpoint: '${packet.address.address}:$port');
  }

  static bool _isLocal(InternetAddress address) {
    if (address.type != InternetAddressType.IPv4) return false;
    final [a, b, _, _] = address.rawAddress;
    return address.isLoopback ||
        a == 10 ||
        a == 172 && b >= 16 && b <= 31 ||
        a == 192 && b == 168 ||
        a == 169 && b == 254;
  }

  void _publish() =>
      _onChange(List.unmodifiable(_seen.values.map((e) => e.peer)));

  void _finish({required bool failed}) {
    if (_closed) return;
    close();
    _onStopped(failed);
  }

  void close() {
    if (_closed) return;
    _closed = true;
    _timer.cancel();
    unawaited(_events.cancel());
    _socket.close();
  }
}
