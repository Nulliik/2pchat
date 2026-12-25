import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as path;

import '../engine/engine_service.dart';
import '../peer/peer_message_store.dart';
import '../profile/preview_profile.dart';
import '../profile/sealed_text.dart';

/// A GIF the user keeps to send again. [id] is the digest of its content;
/// [meta] names the sealed file in the engine's store.
typedef SavedGif = ({String id, String meta, int size});

/// The user's saved GIFs, newest first. The list is sealed in the profile and
/// the pictures are sealed files of the engine: nothing of them is in the
/// clear.
class SavedGifs extends ChangeNotifier {
  SavedGifs(this._profile, this._engine);

  static const maxGifs = 200;
  static const maxBytes = 20 * 1024 * 1024;

  final PreviewProfile _profile;
  final EngineService _engine;
  final _pictures = <String, Future<Uint8List?>>{};
  List<SavedGif> _gifs = const [];
  Future<void> _queue = Future.value();

  List<SavedGif> get gifs => _gifs;

  /// Whether [data] is a GIF that can be kept.
  static bool isGif(Uint8List data) {
    if (data.length <= 13 || data.length > maxBytes) return false;
    final header = ascii.decode(data.sublist(0, 6), allowInvalid: true);
    return header == 'GIF87a' || header == 'GIF89a';
  }

  static String digest(Uint8List data) => sha256.convert(data).toString();

  Future<void> load() async {
    final text = await (await _index()).load();
    if (text == null) return;
    try {
      _gifs = List.unmodifiable([
        for (final item in (jsonDecode(text) as List).cast<Map>())
          (
            id: item['id'] as String,
            meta: item['meta'] as String,
            size: (item['size'] as num).toInt(),
          ),
      ]);
    } catch (_) {
      _gifs = const [];
    }
    notifyListeners();
  }

  /// Keeps [data]; one already kept moves to the front. False if it is not a
  /// GIF that can be kept.
  Future<bool> add(Uint8List data) => _inOrder(() async {
    if (!isGif(data)) return false;
    final id = digest(data);
    final known = _gifs.where((gif) => gif.id == id).firstOrNull;
    final SavedGif gif;
    if (known != null) {
      gif = known;
    } else {
      final meta = await _engine.prepareData(
        data,
        'saved.gif',
        PeerMessageStore.newId(),
      );
      gif = (id: id, meta: meta, size: data.length);
      _pictures[meta] = Future.value(data);
    }
    final rest = [
      for (final other in _gifs)
        if (other.id != id) other,
    ];
    final kept = [gif, ...rest.take(maxGifs - 1)];
    await _save(kept);
    for (final dropped in rest.skip(maxGifs - 1)) {
      await _delete(dropped);
    }
    return true;
  });

  Future<void> remove(SavedGif gif) => _inOrder(() async {
    if (!_gifs.contains(gif)) return;
    await _save([
      for (final other in _gifs)
        if (other != gif) other,
    ]);
    await _delete(gif);
  });

  /// The picture of [gif]; null if it cannot be read.
  Future<Uint8List?> picture(SavedGif gif) {
    if (_pictures.length > 60) _pictures.clear();
    return _pictures[gif.meta] ??= () async {
      try {
        return await _engine.readFile(
          _engine.fingerprint,
          gif.meta,
          outgoing: true,
        );
      } catch (_) {
        return null;
      }
    }();
  }

  Future<void> _save(List<SavedGif> gifs) async {
    final index = await _index();
    if (gifs.isEmpty) {
      await index.delete();
    } else {
      await index.save(
        jsonEncode([
          for (final gif in gifs)
            {'id': gif.id, 'meta': gif.meta, 'size': gif.size},
        ]),
      );
    }
    _gifs = List.unmodifiable(gifs);
    notifyListeners();
  }

  Future<void> _delete(SavedGif gif) async {
    _pictures.remove(gif.meta);
    try {
      await _engine.deleteFile(_engine.fingerprint, gif.meta, outgoing: true);
    } catch (_) {
      // A file already gone is fine.
    }
  }

  Future<T> _inOrder<T>(Future<T> Function() action) {
    final result = _queue.then((_) => action());
    _queue = result.then<void>((_) {}, onError: (_) {});
    return result;
  }

  Future<SealedText> _index() async => SealedText(
    File(path.join((await _profile.directory()).path, 'saved-gifs')),
    'gifs/index',
  );
}
