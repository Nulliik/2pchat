import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:path/path.dart' as path;

/// Error code returned by the Go engine, such as `offline` or `peer`.
class EngineFailure implements Exception {
  const EngineFailure(this.code);
  final String code;

  @override
  String toString() => 'EngineFailure($code)';
}

typedef _ClientC = Int64 Function();
typedef _ClientDart = int Function();
typedef _ClientCloseC = Void Function(Int64);
typedef _ClientCloseDart = void Function(int);
typedef _SubmitC = Int32 Function(Int64, Int64, Pointer<Utf8>, Int32);
typedef _SubmitDart = int Function(int, int, Pointer<Utf8>, int);
typedef _RepliesC = Pointer<Utf8> Function(Int64, Int32);
typedef _RepliesDart = Pointer<Utf8> Function(int, int);
typedef _WaitC = Pointer<Utf8> Function(Uint64, Uint64, Int32);
typedef _WaitDart = Pointer<Utf8> Function(int, int, int);
typedef _FreeC = Void Function(Pointer<Utf8>);
typedef _FreeDart = void Function(Pointer<Utf8>);

/// Safe diagnostic code for a Dart FFI library load or symbol lookup failure.
String nativeLibraryFailureCode(Object error, {bool symbol = false}) {
  if (symbol) return 'native-ffi-symbol';
  final message = error is ArgumentError
      ? '${error.message}'.toLowerCase()
      : '';
  bool hasAny(List<String> needles) =>
      needles.any((needle) => message.contains(needle));
  if (hasAny(const ['cannot locate symbol', 'undefined symbol'])) {
    return 'native-ffi-symbol';
  }
  if (hasAny(const ['page(', 'not page', 'not aligned', 'alignment'])) {
    return 'native-ffi-alignment';
  }
  if (hasAny(const [
    '32-bit',
    '64-bit',
    'elf class',
    'e_machine',
    'wrong architecture',
  ])) {
    return 'native-ffi-abi';
  }
  if (hasAny(const ['not found', 'no such file'])) {
    return 'native-ffi-not-found';
  }
  if (hasAny(const [
    'bad elf',
    'invalid elf',
    'elf magic',
    'file too short',
    'unexpected e_type',
    'truncated',
    'dt_hash',
    'dt_gnu_hash',
  ])) {
    return 'native-ffi-format';
  }
  if (hasAny(const ['namespace', 'permission', 'not accessible', 'denied'])) {
    return 'native-ffi-denied';
  }
  return 'native-ffi-other';
}

/// Symbols of the Go library. Each isolate opens the library once.
class _Library {
  _Library._(DynamicLibrary library)
    : client = library.lookupFunction<_ClientC, _ClientDart>('EngineClient'),
      clientClose = library.lookupFunction<_ClientCloseC, _ClientCloseDart>(
        'EngineClientClose',
      ),
      submit = library.lookupFunction<_SubmitC, _SubmitDart>('EngineSubmit'),
      replies = library.lookupFunction<_RepliesC, _RepliesDart>(
        'EngineReplies',
      ),
      wait = library.lookupFunction<_WaitC, _WaitDart>('EngineWait'),
      free = library.lookupFunction<_FreeC, _FreeDart>('PreviewFree');

  static _Library? _instance;
  static _Library get instance => _instance ??= _open();

  static _Library _open() {
    final DynamicLibrary library;
    try {
      library = DynamicLibrary.open(
        Platform.isWindows
            ? path.join(
                path.dirname(Platform.resolvedExecutable),
                '2pchat_preview.dll',
              )
            : 'lib2pchat_preview.so',
      );
    } on ArgumentError catch (error) {
      throw EngineFailure(nativeLibraryFailureCode(error));
    }
    try {
      return _Library._(library);
    } on ArgumentError catch (error) {
      throw EngineFailure(nativeLibraryFailureCode(error, symbol: true));
    }
  }

  final _ClientDart client;
  final _ClientCloseDart clientClose;
  final _SubmitDart submit;
  final _RepliesDart replies;
  final _WaitDart wait;
  final _FreeDart free;

  Map<String, Object?> take(Pointer<Utf8> reply) {
    if (reply == nullptr) throw const EngineFailure('native');
    try {
      return decodeEngineReply(reply.toDartString());
    } finally {
      free(reply);
    }
  }
}

Map<String, Object?> decodeEngineReply(String json) => _checked(_parse(json));

Map<String, Object?> _checked(Map<String, Object?> reply) {
  if (reply['error'] case final String error) throw EngineFailure(error);
  return reply;
}

/// [json] with its `data` already as bytes, so that a large file is never
/// decoded on the thread that draws the screen.
Map<String, Object?> _parse(String json) {
  final reply = (jsonDecode(json) as Map).cast<String, Object?>();
  if (reply['data'] case final String data) {
    try {
      reply['data'] = base64Decode(data);
    } on FormatException {
      // Not bytes; left as it is.
    }
  }
  return reply;
}

/// The bytes of [value], the `data` of a reply.
Uint8List engineBytes(Object? value) => switch (value) {
  final Uint8List bytes => bytes,
  final String text => base64Decode(text),
  _ => throw const EngineFailure('native'),
};

/// Commands may carry bytes; they are written as base64 off the screen's
/// thread.
String _encode(Map<String, Object?> command) => jsonEncode(
  command,
  toEncodable: (value) => value is Uint8List
      ? base64Encode(value)
      : throw JsonUnsupportedObjectError(value),
);

/// Runs engine commands without ever waiting in line: one isolate encodes and
/// starts them, another takes the replies as they come. A command may wait for
/// a peer for minutes; the engine decides which ones keep their order.
class EngineCommands {
  EngineCommands._(this._client, this._isolates, this._requests, this._port);

  final int _client;
  final List<Isolate> _isolates;
  final SendPort _requests;
  final ReceivePort _port;
  final _pending = <int, Completer<Map<String, Object?>>>{};
  int _next = 0;

  static Future<EngineCommands> start() async {
    final client = _Library.instance.client();
    final port = ReceivePort();
    final ready = Completer<SendPort>();
    late final EngineCommands commands;
    port.listen((message) {
      switch (message) {
        case final SendPort requests:
          ready.complete(requests);
        case (final int id, final Map<String, Object?> reply):
          commands._done(id, reply);
        case final int id:
          commands._pending
              .remove(id)
              ?.completeError(const EngineFailure('native'));
      }
    });
    final isolates = [
      await Isolate.spawn(_submit, (port.sendPort, client)),
      await Isolate.spawn(_collect, (port.sendPort, client)),
    ];
    commands = EngineCommands._(client, isolates, await ready.future, port);
    return commands;
  }

  void _done(int id, Map<String, Object?> reply) {
    final completer = _pending.remove(id);
    if (completer == null) return;
    try {
      completer.complete(_checked(reply));
    } on EngineFailure catch (failure) {
      completer.completeError(failure);
    } catch (_) {
      completer.completeError(const EngineFailure('native'));
    }
  }

  Future<Map<String, Object?>> call(Map<String, Object?> command) {
    final id = _next++;
    final completer = Completer<Map<String, Object?>>();
    _pending[id] = completer;
    _requests.send((id, command));
    return completer.future;
  }

  void stop() {
    _Library.instance.clientClose(_client);
    for (final isolate in _isolates) {
      isolate.kill(priority: Isolate.immediate);
    }
    _port.close();
    for (final completer in _pending.values) {
      completer.completeError(const EngineFailure('closed'));
    }
    _pending.clear();
  }

  static void _submit((SendPort, int) args) {
    final (out, client) = args;
    final requests = ReceivePort();
    out.send(requests.sendPort);
    requests.listen((message) {
      final (id, command) = message as (int, Map<String, Object?>);
      try {
        final library = _Library.instance;
        using((arena) {
          final bytes = utf8.encode(_encode(command));
          final native = arena<Uint8>(bytes.length + 1);
          native.asTypedList(bytes.length).setAll(0, bytes);
          if (library.submit(client, id, native.cast(), bytes.length) != 0) {
            out.send(id);
          }
        });
      } catch (_) {
        out.send(id);
      }
    });
  }

  static void _collect((SendPort, int) args) {
    final (out, client) = args;
    final library = _Library.instance;
    while (true) {
      final reply = library.replies(client, 1000);
      if (reply == nullptr) return;
      final String text;
      try {
        text = reply.toDartString();
      } finally {
        library.free(reply);
      }
      if (text.isEmpty) continue;
      final end = text.indexOf('\n');
      final id = int.parse(text.substring(0, end));
      try {
        out.send((id, _parse(text.substring(end + 1))));
      } catch (_) {
        out.send(id);
      }
    }
  }
}

/// Delivers engine events from a dedicated isolate that blocks in EngineWait.
/// Each batch is a JSON array of events; `null` means the engine closed.
class EngineEventPump {
  EngineEventPump._(this._isolate, this._port);

  final Isolate _isolate;
  final ReceivePort _port;

  static Future<EngineEventPump> start(
    int token,
    int cursor,
    void Function(List<Map<String, Object?>>? batch) onBatch,
  ) async {
    final port = ReceivePort();
    port.listen((message) {
      if (message == null) {
        onBatch(null);
        return;
      }
      onBatch((message as List).cast<Map<String, Object?>>());
    });
    final isolate = await Isolate.spawn(_pump, (port.sendPort, token, cursor));
    return EngineEventPump._(isolate, port);
  }

  void stop() {
    _isolate.kill(priority: Isolate.immediate);
    _port.close();
  }

  static void _pump((SendPort, int, int) args) {
    final (out, token, start) = args;
    final library = _Library.instance;
    var cursor = start;
    while (true) {
      final Map<String, Object?> reply;
      try {
        reply = library.take(library.wait(token, cursor, 1000));
      } on EngineFailure {
        out.send(null);
        return;
      }
      final events = reply['events'] as List? ?? const [];
      if (events.isEmpty) continue;
      cursor = ((events.last as Map)['seq'] as num).toInt();
      out.send([
        for (final event in events)
          Map<String, Object?>.of((event as Map).cast<String, Object?>()),
      ]);
    }
  }
}
