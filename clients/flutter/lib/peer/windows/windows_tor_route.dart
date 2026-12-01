import 'dart:async';
import 'dart:io';

import 'package:path/path.dart' as path;

import '../../messenger/tor_bridges.dart';
import '../native_peer_api.dart';
import '../peer_routes.dart';
import 'route_process.dart';
import 'tor_control.dart';

class WindowsTorRoute implements RouteHandle {
  WindowsTorRoute._(this._child, this._directory, this._port, this._key) {
    unawaited(
      _child.exitCode.then<void>((_) {
        if (!_closed && !_failed) _fail('torProcess');
      }),
    );
    unawaited(_child.stdout.drain<void>().catchError((Object _) {}));
    unawaited(_child.stderr.drain<void>().catchError((Object _) {}));
    _timer = Timer.periodic(
      const Duration(seconds: 1),
      (_) => unawaited(_advance()),
    );
  }

  final Process _child;
  final Directory _directory;
  final int _port;
  final RouteKeyMaterial? _key;
  final _startup = Stopwatch()..start();
  late final Timer _timer;
  TorControl? _control;
  Future<void>? _pending;
  bool _closed = false;
  bool _failed = false;
  int _progress = 0;
  String? _issue;
  String? _onion;
  String _proxy = '';

  @override
  RouteState get state {
    final ready = !_failed && !_closed && _onion != null && _progress == 100;
    return routeState(
      ready: ready,
      failed: _failed || _closed,
      endpoint: ready ? '$_onion.onion:$_port' : null,
      proxy: ready ? _proxy : '',
      progress: _progress,
      bootstrapIssue: _issue,
    );
  }

  static Future<WindowsTorRoute> open(
    String bundle,
    String profile,
    int port, {
    required Future<void> Function(int pid) supervise,
    RouteKeyMaterial? key,
    List<String> bridges = const [],
  }) async {
    final configured = Platform.environment['TWOPCHAT_TOR_EXE'];
    final binary = configured ?? path.join(bundle, 'tor', 'tor.exe');
    if (!path.isAbsolute(binary) || !await File(binary).exists()) {
      throw const PeerFailure('torMissing');
    }
    // Relative to Tor's folder: its configuration has no quoting for this path.
    const plugin = r'pluggable_transports\lyrebird.exe';
    if (bridges.isNotEmpty &&
        !await File(path.join(path.dirname(binary), plugin)).exists()) {
      throw const PeerFailure('torMissing');
    }
    final root = Directory(path.join(profile, 'tor-runtime'));
    await root.create(recursive: true);
    final network = Directory(path.join(root.path, 'network'));
    await network.create(recursive: true);
    final session = await root.createTemp('control-');
    Process? child;
    try {
      final config = File(path.join(session.path, 'torrc'));
      final settings = [
        'DataDirectory ${_quoted(network.path)}',
        'SocksPort auto IsolateDestAddr IsolateDestPort',
        'ControlPort auto',
        'ControlPortWriteToFile ${_quoted(path.join(session.path, 'port'))}',
        'CookieAuthentication 1',
        'CookieAuthFile ${_quoted(path.join(session.path, 'cookie'))}',
        'SafeSocks 1',
        'SafeLogging 1',
        'ClientOnly 1',
        '__OwningControllerProcess $pid',
        'Log notice stdout',
        ...torBridgeConfig(bridges, plugin),
      ];
      await config.writeAsString('${settings.join('\n')}\n', flush: true);
      final started = await Process.start(binary, [
        '-f',
        config.path,
      ], workingDirectory: path.dirname(binary));
      child = started;
      await supervise(started.pid);
      return WindowsTorRoute._(started, session, port, key);
    } catch (_) {
      try {
        if (child != null) {
          child.kill();
          await stopRouteProcess(child);
        }
      } finally {
        await _removeSession(session);
      }
      throw const PeerFailure('torProcess');
    }
  }

  Future<void> _advance() async {
    if (_closed || _failed || _pending != null || _progress == 100) return;
    final update = _update();
    _pending = update;
    try {
      await update;
    } catch (_) {
      if (!_closed && !_failed) _fail('torControl');
    } finally {
      _pending = null;
    }
  }

  Future<void> _update() async {
    if (_control == null) {
      final file = File(path.join(_directory.path, 'port'));
      final cookie = File(path.join(_directory.path, 'cookie'));
      if (!await file.exists() ||
          !await cookie.exists() ||
          await cookie.length() != 32) {
        if (_startup.elapsed > const Duration(seconds: 15)) _fail('torControl');
        return;
      }
      if (await file.length() > 128) {
        throw const FormatException('Invalid Tor control file');
      }
      final match = RegExp(r'^PORT=127\.0\.0\.1:([0-9]{1,5})$')
          .firstMatch((await file.readAsString()).trim());
      final port = match == null ? 0 : int.parse(match[1]!);
      if (port < 1 || port > 65535) {
        throw const FormatException('Invalid Tor control port');
      }
      final bytes = await cookie.readAsBytes();
      try {
        _control = await TorControl.connect(port, bytes);
      } finally {
        bytes.fillRange(0, bytes.length, 0);
      }
      if (_closed || _failed) return;
      _proxy = await _control!.socksAddress();
      _onion = await _control!.publish(
        _port,
        key: _key?.key,
        host: _key?.host,
      );
    }
    if (_closed || _failed) return;
    final bootstrap = await _control!.bootstrap();
    _progress = bootstrap.progress;
    _issue = bootstrap.issue;
  }

  void _fail(String code) {
    _failed = true;
    _issue = code;
    _timer.cancel();
    _child.kill();
  }

  @override
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    _timer.cancel();
    try {
      // Closing the authenticated connection stops Tor after TAKEOWNERSHIP.
      if (_control case final control?) {
        await control.close();
      } else {
        _child.kill();
      }
      await stopRouteProcess(_child);
      await _pending?.catchError((Object _) {});
      await _control?.close();
    } finally {
      await _removeSession(_directory);
    }
  }
}

String _quoted(String path) => '"${path.replaceAll('\\', '/')}"';

Future<void> _removeSession(Directory directory) async {
  // These are the only files created for the controller in its fresh directory.
  for (final name in ['torrc', 'port', 'cookie']) {
    final file = File(path.join(directory.path, name));
    if (await file.exists()) await file.delete();
  }
  if (await directory.exists()) await directory.delete();
}
