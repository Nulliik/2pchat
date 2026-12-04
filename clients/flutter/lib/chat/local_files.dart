import 'dart:typed_data';

import '../engine/engine_service.dart';
import '../peer/peer_message_store.dart';

/// Where the attachments of local chats are kept: sealed files of the engine,
/// inside the profile. Only their metadata, which holds the key, names them.
abstract interface class LocalFileStore {
  /// Seals a copy of the file at [path]; the caller may remove the file.
  Future<String> sealFile(String path, String name);
  Future<String> sealData(Uint8List data, String name);

  /// The content of a small file, for display.
  Future<Uint8List> read(String meta);
  Future<void> delete(String meta);
}

/// The engine's store, as for stickers and wallpapers: files of this device
/// that go to nobody.
class EngineLocalFiles implements LocalFileStore {
  const EngineLocalFiles(this._engine);

  final EngineService _engine;

  @override
  Future<String> sealFile(String path, String name) =>
      _engine.prepareFile(path, name, PeerMessageStore.newId());

  @override
  Future<String> sealData(Uint8List data, String name) =>
      _engine.prepareData(data, name, PeerMessageStore.newId());

  @override
  Future<Uint8List> read(String meta) =>
      _engine.readFile(_engine.fingerprint, meta, outgoing: true);

  @override
  Future<void> delete(String meta) =>
      _engine.deleteFile(_engine.fingerprint, meta, outgoing: true);
}
