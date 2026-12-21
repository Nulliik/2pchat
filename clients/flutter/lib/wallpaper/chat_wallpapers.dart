import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as path;

import '../engine/engine_service.dart';
import '../peer/peer_message_store.dart';
import '../profile/picture_limits.dart';
import '../profile/preview_profile.dart';
import '../profile/sealed_text.dart';

/// The background of one conversation.
@immutable
class ChatWallpaper {
  const ChatWallpaper({
    this.meta = '',
    this.dim = 30,
    this.blur = false,
    this.own = false,
    this.unsent = false,
  });

  static const maxDim = 80;

  /// The sealed picture; empty without one.
  final String meta;

  /// Percent of black over the picture.
  final int dim;
  final bool blur;

  /// Chosen for this device only; a wallpaper of the contact does not replace it.
  final bool own;

  /// The contact has not got it yet.
  final bool unsent;

  ChatWallpaper sent() =>
      ChatWallpaper(meta: meta, dim: dim, blur: blur, own: own);
}

/// Wallpapers per conversation. Pictures are in the engine's sealed store, and
/// choices are sealed here.
class ChatWallpapers extends ChangeNotifier {
  ChatWallpapers(this._profile, this._engine);

  final PreviewProfile _profile;
  final EngineService _engine;
  final _known = <String, ChatWallpaper>{};
  final _pictures = <String, Future<Uint8List?>>{};
  final _loaded = <String>{};
  final _loading = <String, Future<void>>{};
  Future<void> _order = Future.value();

  /// Called when the picture both see changed. [outgoing] is true if this user
  /// did it.
  Future<void> Function(
    String peer, {
    required bool outgoing,
    required bool removed,
  })?
  onShared;

  ChatWallpaper of(String peer) => _known[peer] ?? const ChatWallpaper();

  /// A stable storage key for a group's device-local wallpaper.
  static String groupKey(String group) =>
      base64Encode(utf8.encode('2pchat-group-wallpaper:$group'));

  Future<void> load(Iterable<String> peers) async {
    for (final peer in peers) {
      await loadOne(peer);
    }
  }

  /// Loads one conversation's saved wallpaper, including a group override.
  Future<void> loadOne(String peer) {
    if (_loaded.contains(peer)) return Future.value();
    return _loading[peer] ??= _loadOne(peer).whenComplete(() {
      _loading.remove(peer);
    });
  }

  Future<void> _loadOne(String peer) async {
    final text = await (await _file(peer)).load();
    if (text != null) {
      try {
        final value = jsonDecode(text) as Map;
        _known[peer] = ChatWallpaper(
          meta: value['meta'] as String,
          dim: value['dim'] as int,
          blur: value['blur'] as bool,
          own: value['own'] as bool,
          unsent: value['unsent'] as bool,
        );
      } catch (_) {
        // A decoration.
      }
    }
    _loaded.add(peer);
    notifyListeners();
  }

  /// The picture of [peer]'s conversation, if it can be shown.
  Future<Uint8List?> picture(String peer) {
    final meta = of(peer).meta;
    if (meta.isEmpty) return Future.value();
    if (_pictures.length > 8) _pictures.clear();
    return _pictures[meta] ??= _read(meta);
  }

  Future<Uint8List?> _read(String meta) async {
    try {
      final data = await _engine.readFile(
        _engine.fingerprint,
        meta,
        outgoing: true,
      );
      return await pictureFits(data, maxPixels: 16 * 1000 * 1000) ? data : null;
    } on EngineFailure {
      return null;
    }
  }

  /// Sets a wallpaper. [png] null keeps the picture, empty removes it.
  Future<void> set(
    String peer, {
    Uint8List? png,
    required int dim,
    required bool blur,
    required bool forBoth,
  }) => _inOrder(() async {
    await loadOne(peer);
    final old = of(peer);
    var meta = old.meta;
    if (png != null) {
      meta = png.isEmpty
          ? ''
          : await _engine.prepareData(
              await _engine.encodePicture(png, PictureFormat.wallpaper),
              'wallpaper',
              PeerMessageStore.newId(),
            );
    }
    await _replace(
      peer,
      old,
      ChatWallpaper(
        meta: meta,
        dim: dim,
        blur: blur,
        own: !forBoth && meta.isNotEmpty,
        unsent: forBoth,
      ),
    );
    if (forBoth && meta != old.meta) {
      await onShared?.call(peer, outgoing: true, removed: meta.isEmpty);
    }
  });

  /// Sets a device-local wallpaper override. Empty meta suppresses a shared
  /// wallpaper without changing the group for other members.
  Future<void> setLocal(
    String peer, {
    Uint8List? png,
    required int dim,
    required bool blur,
  }) => _inOrder(() async {
    await loadOne(peer);
    final old = of(peer);
    var meta = old.meta;
    if (png != null) {
      meta = png.isEmpty
          ? ''
          : await _engine.prepareData(
              await _engine.encodePicture(png, PictureFormat.wallpaper),
              'wallpaper',
              PeerMessageStore.newId(),
            );
    }
    final now = ChatWallpaper(meta: meta, dim: dim, blur: blur, own: true);
    await _store(peer, now);
    if (old.meta != meta) await _delete(old.meta);
    notifyListeners();
  });

  /// Applies what a contact set for both.
  Future<void> receive(
    String peer, {
    required String meta,
    required int dim,
    required bool blur,
  }) => _inOrder(() async {
    final old = of(peer);
    if (old.own) {
      await _delete(meta);
      return;
    }
    await _replace(
      peer,
      old,
      ChatWallpaper(
        meta: meta,
        dim: dim.clamp(0, ChatWallpaper.maxDim),
        blur: blur,
      ),
    );
    if (meta != old.meta) {
      await onShared?.call(peer, outgoing: false, removed: meta.isEmpty);
    }
  });

  /// Sends what the contact has not got.
  Future<void> pump(String peer) async {
    final current = of(peer);
    if (!current.unsent) return;
    await _engine.sendWallpaper(
      peer,
      current.meta,
      dim: current.dim,
      blur: current.blur,
    );
    await _inOrder(() async {
      if (!identical(of(peer), current)) return;
      await _store(peer, current.sent());
    });
  }

  Future<void> forget(String peer) => _inOrder(() async {
    await _replace(peer, of(peer), const ChatWallpaper());
  });

  Future<void> _replace(
    String peer,
    ChatWallpaper old,
    ChatWallpaper now,
  ) async {
    await _store(peer, now);
    if (old.meta != now.meta) await _delete(old.meta);
    notifyListeners();
  }

  Future<void> _store(String peer, ChatWallpaper value) async {
    final file = await _file(peer);
    if (value.meta.isEmpty && !value.unsent && !value.own) {
      await file.delete();
      _known.remove(peer);
      return;
    }
    await file.save(
      jsonEncode({
        'meta': value.meta,
        'dim': value.dim,
        'blur': value.blur,
        'own': value.own,
        'unsent': value.unsent,
      }),
    );
    _known[peer] = value;
  }

  Future<void> _delete(String meta) async {
    _pictures.remove(meta);
    if (meta.isEmpty) return;
    await _engine
        .deleteFile(_engine.fingerprint, meta, outgoing: true)
        .catchError((Object _) {});
  }

  Future<void> _inOrder(Future<void> Function() run) =>
      _order = _order.catchError((Object _) {}).then((_) => run());

  Future<SealedText> _file(String peer) async => SealedText(
    File(
      path.join(
        (await _profile.directory()).path,
        'wallpapers',
        fingerprintFileName(peer),
      ),
    ),
    'wallpaper/$peer',
  );
}
