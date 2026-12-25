import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import 'profile_backup.dart';

/// Moves a backup between two devices of one user in the same network.
///
/// One device shows a code with its addresses and a new secret, the other connects.
/// Both prove that they know the secret. The backup itself is sealed with a password
/// made of it, so that the network sees nothing but its size.

enum MoveRole { send, receive }

enum MoveProblem {
  /// Nobody with the secret at any of the addresses.
  unreachable,

  /// This device is in no network.
  offline,

  /// Both devices send, or both receive.
  role,

  /// The profile is of a later version of the application.
  newer,

  /// The connection ended, or what came is not what was sent.
  broken,
}

class MoveFailure implements Exception {
  const MoveFailure(this.problem);
  final MoveProblem problem;

  @override
  String toString() => 'MoveFailure(${problem.name})';
}

const _protocol = 1;
const _keySize = 32;
const _maxFrame = 1 << 20;
const _handshakeTime = Duration(seconds: 10);
const _aliveEvery = Duration(seconds: 5);

/// What the code says: how to reach the device that shows it.
class MoveCode {
  const MoveCode({
    required this.role,
    required this.key,
    required this.port,
    required this.addresses,
  });

  static const _prefix = '2pchat-move';

  /// Of the device that shows the code.
  final MoveRole role;
  final Uint8List key;
  final int port;
  final List<String> addresses;

  @override
  String toString() => [
    _prefix,
    _protocol,
    role.name,
    port,
    base64Url.encode(key),
    addresses.join(','),
  ].join('/');

  /// Null if [text] is not a code of this version.
  static MoveCode? parse(String text) {
    final parts = text.trim().split('/');
    if (parts.length != 6 || parts[0] != _prefix || parts[1] != '$_protocol') {
      return null;
    }
    final role = MoveRole.values.asNameMap()[parts[2]];
    final port = int.tryParse(parts[3]) ?? 0;
    final addresses = parts[5].split(',');
    final Uint8List key;
    try {
      key = base64Url.decode(parts[4]);
    } on FormatException {
      return null;
    }
    if (role == null ||
        port < 1 ||
        port > 65535 ||
        key.length != _keySize ||
        addresses.length > 16 ||
        addresses.any((a) => InternetAddress.tryParse(a) == null)) {
      return null;
    }
    return MoveCode(role: role, key: key, port: port, addresses: addresses);
  }
}

/// Waits for the device that reads the code.
class MoveHost {
  MoveHost._(this._server, this.code, this._layouts) {
    _server.listen(_accept, onError: (Object _) {});
    unawaited(link.then<void>((_) {}, onError: (Object _) {}));
  }

  /// Fails with [MoveProblem.offline] without [addresses].
  static Future<MoveHost> start(
    MoveRole role,
    List<String> addresses, {
    Map<String, int> layouts = backupLayouts,
  }) async {
    if (addresses.isEmpty) throw const MoveFailure(MoveProblem.offline);
    ServerSocket server;
    try {
      server = await ServerSocket.bind(InternetAddress.anyIPv6, 0);
    } on SocketException {
      server = await ServerSocket.bind(InternetAddress.anyIPv4, 0);
    }
    final code = MoveCode(
      role: role,
      key: _random(_keySize),
      port: server.port,
      addresses: addresses,
    );
    return MoveHost._(server, code, layouts);
  }

  static const _maxPending = 8;

  final ServerSocket _server;
  final MoveCode code;
  final Map<String, int> _layouts;
  final _pending = <Socket>{};
  final _link = Completer<MoveLink>();

  /// The first device that proves to know the secret.
  Future<MoveLink> get link => _link.future;

  Future<void> _accept(Socket socket) async {
    if (_link.isCompleted || _pending.length >= _maxPending) {
      socket.destroy();
      return;
    }
    _pending.add(socket);
    try {
      final link = await MoveLink._open(
        socket,
        code.key,
        code.role,
        _layouts,
        host: true,
        // Only one connection of the other device is answered.
        accept: () {
          if (_link.isCompleted || _taken) return false;
          return _taken = true;
        },
      ).timeout(_handshakeTime);
      _pending.remove(socket);
      if (_link.isCompleted) return link.close();
      _link.complete(link);
      _stop();
    } on MoveFailure catch (failure) {
      socket.destroy();
      if (_link.isCompleted || failure.problem == MoveProblem.broken) return;
      _link.completeError(failure);
      _stop();
    } catch (_) {
      // A stranger, or a connection that broke.
      socket.destroy();
    } finally {
      _pending.remove(socket);
    }
  }

  bool _taken = false;

  void _stop() {
    unawaited(_server.close());
    for (final socket in _pending) {
      socket.destroy();
    }
  }

  /// Stops waiting. A [link] that was made stays.
  void close() {
    if (!_link.isCompleted) {
      _link.completeError(const MoveFailure(MoveProblem.broken));
    }
    _stop();
  }
}

/// Connects to the device that shows [code].
Future<MoveLink> joinMove(
  MoveCode code, {
  Map<String, int> layouts = backupLayouts,
  Duration timeout = const Duration(seconds: 8),
}) {
  final role = code.role == MoveRole.send ? MoveRole.receive : MoveRole.send;
  final result = Completer<MoveLink>();
  var left = code.addresses.length;
  var problem = MoveProblem.unreachable;
  Future<void> attempt(String address) async {
    Socket? socket;
    try {
      socket = await Socket.connect(address, code.port, timeout: timeout);
      if (result.isCompleted) return socket.destroy();
      final link = await MoveLink._open(
        socket,
        code.key,
        role,
        layouts,
        host: false,
      ).timeout(_handshakeTime);
      if (result.isCompleted) return link.close();
      result.complete(link);
    } catch (error) {
      socket?.destroy();
      if (error is MoveFailure && error.problem != MoveProblem.broken) {
        problem = error.problem;
      }
    } finally {
      if (--left == 0 && !result.isCompleted) {
        result.completeError(MoveFailure(problem));
      }
    }
  }

  for (final address in code.addresses) {
    unawaited(attempt(address));
  }
  return result.future;
}

abstract final class _Frame {
  static const hello = 1;
  static const proof = 2;
  static const alive = 3;
  static const begin = 4;
  static const size = 5;
  static const data = 6;
  static const end = 7;
  static const received = 8;
  static const moved = 9;
}

/// A connection between two devices that both know the secret.
class MoveLink {
  MoveLink._(this._socket, this._key, this.role)
    : _input = StreamIterator(_socket) {
    // Writing to a connection that ended fails here; reading tells of it.
    unawaited(_socket.done.then<void>((_) {}, onError: (Object _) {}));
  }

  static Future<MoveLink> _open(
    Socket socket,
    Uint8List key,
    MoveRole role,
    Map<String, int> layouts, {
    required bool host,
    bool Function()? accept,
  }) async {
    socket.setOption(SocketOption.tcpNoDelay, true);
    final link = MoveLink._(socket, key, role);
    final own = utf8.encode(
      jsonEncode({
        'nonce': base64Encode(_random(_keySize)),
        'role': role.name,
        'layouts': layouts,
      }),
    );
    link._send(_Frame.hello, own);
    final other = await link._expect(_Frame.hello);
    link._transcript = Uint8List.fromList(
      sha256.convert([
        ...sha256.convert(host ? own : other).bytes,
        ...sha256.convert(host ? other : own).bytes,
      ]).bytes,
    );
    // The one who connects goes first: a stranger learns nothing here.
    if (!host) link._send(_Frame.proof, link._mac('guest'));
    await link._expectMac(_Frame.proof, host ? 'guest' : 'host');
    if (host) {
      if (accept != null && !accept()) {
        throw const MoveFailure(MoveProblem.broken);
      }
      link._send(_Frame.proof, link._mac('host'));
      await socket.flush();
    }
    final hello = jsonDecode(utf8.decode(other)) as Map;
    if (hello['role'] == role.name) throw const MoveFailure(MoveProblem.role);
    final theirs = (hello['layouts'] as Map).cast<String, int>();
    final (sender, receiver) = role == MoveRole.send
        ? (layouts, theirs)
        : (theirs, layouts);
    if (sender.entries.any((e) => e.value > (receiver[e.key] ?? 0))) {
      throw const MoveFailure(MoveProblem.newer);
    }
    return link;
  }

  /// How long the other side may be silent.
  static const _silence = Duration(seconds: 45);

  final Socket _socket;
  final Uint8List _key;
  final StreamIterator<Uint8List> _input;
  final MoveRole role;
  late final Uint8List _transcript;

  Uint8List _rest = Uint8List(0);
  Timer? _alive;

  /// Six digits that are the same on both devices, and on no other one that might
  /// have read the code.
  String get check {
    final mac = _mac('check');
    final number = ByteData.sublistView(mac).getUint32(0) % 1000000;
    return '$number'.padLeft(6, '0');
  }

  /// Seals the backup on its way.
  String get password => base64Url.encode(_mac('password'));

  Uint8List _mac(String label, [List<int> data = const []]) =>
      Uint8List.fromList(
        Hmac(sha256, _key).convert([
          ...utf8.encode('2pchat move $label\n'),
          ..._transcript,
          ...data,
        ]).bytes,
      );

  void _send(int type, [List<int> data = const []]) {
    final head = ByteData(5)
      ..setUint8(0, type)
      ..setUint32(1, data.length);
    _socket
      ..add(head.buffer.asUint8List())
      ..add(data);
  }

  Future<Uint8List> _read(int count) async {
    final out = BytesBuilder(copy: false);
    while (out.length < count) {
      if (_rest.isEmpty) {
        final bool more;
        try {
          more = await _input.moveNext().timeout(_silence);
        } catch (_) {
          throw const MoveFailure(MoveProblem.broken);
        }
        if (!more) throw const MoveFailure(MoveProblem.broken);
        _rest = _input.current;
        continue;
      }
      final take = min(count - out.length, _rest.length);
      out.add(Uint8List.sublistView(_rest, 0, take));
      _rest = Uint8List.sublistView(_rest, take);
    }
    return out.takeBytes();
  }

  Future<(int, Uint8List)> _next() async {
    while (true) {
      final head = ByteData.sublistView(await _read(5));
      final length = head.getUint32(1);
      if (length > _maxFrame) throw const MoveFailure(MoveProblem.broken);
      final data = await _read(length);
      if (head.getUint8(0) != _Frame.alive) return (head.getUint8(0), data);
    }
  }

  Future<Uint8List> _expect(int wanted) async {
    final (type, data) = await _next();
    if (type != wanted) throw const MoveFailure(MoveProblem.broken);
    return data;
  }

  Future<void> _expectMac(
    int type,
    String label, [
    List<int> data = const [],
  ]) async {
    if (!_same(await _expect(type), _mac(label, data))) {
      throw const MoveFailure(MoveProblem.broken);
    }
  }

  /// Tells the other side from time to time that this one is still there.
  void keepAlive() => _alive ??= Timer.periodic(_aliveEvery, (_) {
    try {
      _send(_Frame.alive);
    } on StateError {
      // Closed; whoever reads or writes is told.
    }
  });

  void _quiet() {
    _alive?.cancel();
    _alive = null;
  }

  /// Sends the profile. [write] makes the backup at a path under [password] after
  /// this device went offline, so that nothing arrives here that is not in it.
  /// [switchOff] is called when the other side has all of it and before it may use
  /// it: there is no moment when both do.
  Future<void> sendProfile({
    required File file,
    required Future<void> Function(String target, String password) write,
    required Future<void> Function() switchOff,
    void Function(int done, int total)? onProgress,
  }) async {
    keepAlive();
    _send(_Frame.begin);
    try {
      await write(file.path, password);
      _quiet();
      final total = await file.length();
      _send(
        _Frame.size,
        (ByteData(8)..setUint64(0, total)).buffer.asUint8List(),
      );
      final hash = _Hash();
      var done = 0;
      final input = await file.open();
      try {
        while (true) {
          final part = await input.read(256 << 10);
          if (part.isEmpty) break;
          hash.add(part);
          _send(_Frame.data, part);
          await _socket.flush().timeout(_silence);
          onProgress?.call(done += part.length, total);
        }
      } finally {
        await input.close();
      }
      final digest = hash.close();
      _send(_Frame.end, _mac('end', digest));
      await _socket.flush().timeout(_silence);
      keepAlive();
      await _expectMac(_Frame.received, 'received', digest);
      _quiet();
      await switchOff();
      _send(_Frame.moved, _mac('moved', digest));
      try {
        await _socket.flush().timeout(_silence);
        // The other side ends the connection. Ending it here could take the last
        // frame away from it.
        while (await _input.moveNext().timeout(_handshakeTime)) {}
      } catch (_) {
        // It is not known whether the other side got it. This one stays off.
      }
    } on SocketException {
      throw const MoveFailure(MoveProblem.broken);
    } on TimeoutException {
      throw const MoveFailure(MoveProblem.broken);
    } on StateError {
      // The socket was closed while something was written.
      throw const MoveFailure(MoveProblem.broken);
    } finally {
      _quiet();
      if (await file.exists()) await file.delete();
    }
  }

  /// Receives the profile to [file]. [check] opens it; what it returns is given back
  /// once the other device is switched off. If anything fails, [file] is removed.
  Future<T> receiveProfile<T>({
    required File file,
    required Future<T> Function(String path, String password) check,
    required Future<void> Function(T value) discard,
    void Function()? onBegin,
    void Function(int done, int total)? onProgress,
  }) async {
    T? opened;
    try {
      keepAlive();
      await _expect(_Frame.begin);
      onBegin?.call();
      final size = await _expect(_Frame.size);
      if (size.length != 8) throw const MoveFailure(MoveProblem.broken);
      final total = ByteData.sublistView(size).getUint64(0);
      final hash = _Hash();
      var done = 0;
      final output = await file.open(mode: FileMode.writeOnly);
      Uint8List end;
      try {
        while (true) {
          final (type, data) = await _next();
          if (type == _Frame.end) {
            end = data;
            break;
          }
          done += data.length;
          if (type != _Frame.data || done > total) {
            throw const MoveFailure(MoveProblem.broken);
          }
          hash.add(data);
          await output.writeFrom(data);
          onProgress?.call(done, total);
        }
        await output.flush();
      } finally {
        await output.close();
      }
      final digest = hash.close();
      if (done != total || !_same(end, _mac('end', digest))) {
        throw const MoveFailure(MoveProblem.broken);
      }
      opened = await check(file.path, password);
      _send(_Frame.received, _mac('received', digest));
      await _expectMac(_Frame.moved, 'moved', digest);
      return opened as T;
    } catch (_) {
      if (opened != null) await discard(opened as T);
      if (await file.exists()) await file.delete();
      rethrow;
    } finally {
      close();
    }
  }

  void close() {
    _quiet();
    _socket.destroy();
  }
}

bool _same(List<int> a, List<int> b) {
  if (a.length != b.length) return false;
  var different = 0;
  for (var i = 0; i < a.length; i++) {
    different |= a[i] ^ b[i];
  }
  return different == 0;
}

/// SHA-256 of data that comes in parts.
class _Hash {
  _Hash() {
    _input = sha256.startChunkedConversion(
      ChunkedConversionSink.withCallback((digests) => _digest = digests.single),
    );
  }

  late final ByteConversionSink _input;
  late Digest _digest;

  void add(List<int> data) => _input.add(data);

  List<int> close() {
    _input.close();
    return _digest.bytes;
  }
}

Uint8List _random(int size) {
  final random = Random.secure();
  return Uint8List.fromList(List.generate(size, (_) => random.nextInt(256)));
}
