import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as path;

import '../engine/engine_service.dart';
import '../peer/peer_message_store.dart';
import '../profile/preview_profile.dart';
import '../profile/sealed_text.dart';
import 'builtin_stickers.dart';

/// One sticker of a pack; [meta] is the sealed picture.
typedef PackSticker = ({String id, String emoji, String meta});

typedef StickerChoice = ({
  StickerPack? pack,
  PackSticker? sticker,
  BuiltinSticker? builtin,
});

/// Keeps a stable sticker reference first and bounds the local history.
List<String> rememberStickerReference(
  List<String> current,
  String reference, {
  int limit = 30,
}) => [
  reference,
  ...current.where((item) => item != reference).take(limit - 1),
];

List<String> toggleStickerReference(List<String> current, String reference) =>
    current.contains(reference)
    ? [
        for (final item in current)
          if (item != reference) item,
      ]
    : [...current, reference];

String? stickerReference(StickerChoice choice) =>
    switch ((choice.builtin, choice.pack, choice.sticker)) {
      (final builtin?, _, _) => 'b:${builtin.pack}:${builtin.id}',
      (null, final pack?, final sticker?) => 'p:${pack.key}:${sticker.id}',
      _ => null,
    };

@immutable
class StickerPack {
  const StickerPack({
    required this.key,
    required this.id,
    required this.title,
    required this.author,
    this.stickers = const [],
    this.sharedWith = const {},
  });

  factory StickerPack.decode(String key, String text) {
    final value = jsonDecode(text) as Map;
    return StickerPack(
      key: key,
      id: value['id'] as String,
      title: value['title'] as String,
      author: value['author'] as String,
      stickers: decodeStickers(value['stickers']),
      sharedWith: {...(value['shared'] as List).cast<String>()},
    );
  }

  static List<PackSticker> decodeStickers(Object? list) => [
    for (final item in (list as List? ?? const []).cast<Map>())
      (
        id: item['id'] as String,
        emoji: item['emoji'] as String? ?? '',
        meta: item['meta'] as String,
      ),
  ];

  static const maxStickers = 120;

  /// Names the pack on this device; [id] is what contacts see and may repeat.
  final String key;
  final String id;
  final String title;
  final String author;
  final List<PackSticker> stickers;

  /// Contacts that got a sticker of this pack and may ask for the rest.
  final Set<String> sharedWith;

  StickerPack copyWith({
    String? title,
    List<PackSticker>? stickers,
    Set<String>? sharedWith,
  }) => StickerPack(
    key: key,
    id: id,
    title: title ?? this.title,
    author: author,
    stickers: stickers ?? this.stickers,
    sharedWith: sharedWith ?? this.sharedWith,
  );

  Map<String, Object?> toJson() => {
    'id': id,
    'title': title,
    'author': author,
    'stickers': [
      for (final s in stickers) {'id': s.id, 'emoji': s.emoji, 'meta': s.meta},
    ],
  };

  String encode() => jsonEncode({
    ...toJson(),
    'shared': [...sharedWith],
  });
}

/// The packs of this user, sealed. The pictures are in the engine's store.
class StickerPacks extends ChangeNotifier {
  StickerPacks(this._profile, this._engine);

  final PreviewProfile _profile;
  final EngineService _engine;
  final _pictures = <String, Future<Uint8List?>>{};
  List<StickerPack> _packs = const [];
  List<String> _recentReferences = const [];
  List<String> _favoriteReferences = const [];

  /// In the order the user chose.
  Future<void> _order = Future.value();

  List<StickerPack> get packs => _packs;

  List<StickerChoice> get recent => [
    for (final reference in _recentReferences) ?_choiceFor(reference),
  ];

  List<StickerChoice> get favorites => [
    for (final reference in _favoriteReferences) ?_choiceFor(reference),
  ];

  bool isFavorite(StickerChoice choice) {
    final reference = stickerReference(choice);
    return reference != null && _favoriteReferences.contains(reference);
  }

  StickerPack? pack(String key) =>
      _packs.where((pack) => pack.key == key).firstOrNull;

  /// The installed pack with the ID carried by a sticker message.
  StickerPack? packById(String id) =>
      _packs.where((pack) => pack.id == id).firstOrNull;

  Future<void> load() async {
    final folder = await _folder();
    if (!await folder.exists()) return;
    final names = [
      await for (final entry in folder.list())
        if (_key.hasMatch(path.basename(entry.path))) path.basename(entry.path),
    ]..sort();
    final packs = <StickerPack>[];
    for (final name in names) {
      final text = await _sealed(folder, name).load();
      if (text == null) continue;
      try {
        packs.add(StickerPack.decode(name, text));
      } catch (_) {
        // An unreadable pack is not shown.
      }
    }
    // Packs the order does not know are the newest.
    final order = (await _orderFile(folder).load())?.split(' ') ?? const [];
    int place(StickerPack pack) {
      final at = order.indexOf(pack.key);
      return at < 0 ? order.length : at;
    }

    _packs = packs
      ..sort((a, b) {
        final byPlace = place(a).compareTo(place(b));
        return byPlace == 0 ? a.key.compareTo(b.key) : byPlace;
      });
    final recent = await _recentFile(folder).load();
    _recentReferences = _decodeReferences(recent, limit: 30);
    _favoriteReferences = _decodeReferences(await _favoriteFile(folder).load());
    notifyListeners();
  }

  /// Records a sticker sent in a conversation on this device.
  Future<void> remember(StickerChoice choice) => _inOrder(() async {
    final reference = stickerReference(choice);
    if (reference == null) return;
    final recent = rememberStickerReference(_recentReferences, reference);
    await _recentFile(await _folder()).save(jsonEncode(recent));
    _recentReferences = recent;
    notifyListeners();
  });

  /// Adds or removes a sticker from this device's favorites.
  Future<void> toggleFavorite(StickerChoice choice) => _inOrder(() async {
    final reference = stickerReference(choice);
    if (reference == null) return;
    final favorites = toggleStickerReference(_favoriteReferences, reference);
    await _favoriteFile(await _folder()).save(jsonEncode(favorites));
    _favoriteReferences = favorites;
    notifyListeners();
  });

  static List<String> _decodeReferences(String? text, {int? limit}) {
    if (text == null) return const [];
    try {
      final values = (jsonDecode(text) as List).whereType<String>();
      return limit == null ? values.toList() : values.take(limit).toList();
    } catch (_) {
      return const [];
    }
  }

  StickerChoice? _choiceFor(String reference) {
    if (reference.startsWith('b:')) {
      final parts = reference.split(':');
      if (parts.length != 3) return null;
      final builtin = builtinStickers
          .where((item) => item.pack == parts[1] && item.id == parts[2])
          .firstOrNull;
      return builtin == null
          ? null
          : (pack: null, sticker: null, builtin: builtin);
    }
    if (!reference.startsWith('p:')) return null;
    final parts = reference.split(':');
    if (parts.length != 3) return null;
    final pack = this.pack(parts[1]);
    final sticker = pack?.stickers
        .where((item) => item.id == parts[2])
        .firstOrNull;
    return pack == null || sticker == null
        ? null
        : (pack: pack, sticker: sticker, builtin: null);
  }

  /// Moves a pack by [offset] places.
  Future<void> move(String key, int offset) => _inOrder(() async {
    final from = _packs.indexWhere((pack) => pack.key == key);
    final to = (from + offset).clamp(0, _packs.length - 1);
    if (from < 0 || from == to) return;
    final packs = [..._packs];
    packs.insert(to, packs.removeAt(from));
    await _orderFile(await _folder())
        .save([for (final pack in packs) pack.key].join(' '));
    _packs = packs;
    notifyListeners();
  });

  /// Moves a sticker within its pack.
  Future<void> moveSticker(String key, PackSticker sticker, int offset) =>
      _change(key, (pack) {
        final from = pack.stickers.indexWhere((s) => s.meta == sticker.meta);
        final to = (from + offset).clamp(0, pack.stickers.length - 1);
        if (from < 0 || from == to) return pack;
        final stickers = [...pack.stickers];
        stickers.insert(to, stickers.removeAt(from));
        return pack.copyWith(stickers: stickers);
      });

  Future<void> setEmoji(String key, PackSticker sticker, String emoji) =>
      _change(
        key,
        (pack) => pack.copyWith(
          stickers: [
            for (final s in pack.stickers)
              s.meta == sticker.meta
                  ? (id: s.id, emoji: emoji, meta: s.meta)
                  : s,
          ],
        ),
      );

  /// Replaces the picture of a sticker.
  Future<void> replace(
    String key,
    PackSticker sticker,
    Future<Uint8List> Function(int side) draw,
  ) async {
    final meta = await _engine.storeSticker(await _encode(draw));
    var replaced = false;
    await _change(
      key,
      (pack) => pack.copyWith(
        stickers: [
          for (final s in pack.stickers)
            if (s.meta == sticker.meta)
              () {
                replaced = true;
                return (id: s.id, emoji: s.emoji, meta: meta);
              }()
            else
              s,
        ],
      ),
    );
    await _delete(replaced ? sticker.meta : meta);
  }

  /// The picture of a sticker, or null.
  Future<Uint8List?> picture(PackSticker sticker) {
    if (_pictures.length > 400) _pictures.clear();
    return _pictures[sticker.meta] ??= () async {
      try {
        return await _engine.readSticker(
          _engine.fingerprint,
          sticker.meta,
          outgoing: true,
        );
      } on EngineFailure {
        return null;
      }
    }();
  }

  /// Prepares a sticker as message [id] for [peer].
  Future<String> prepare(
    StickerPack pack,
    PackSticker sticker,
    String peer,
    String id,
  ) async {
    final meta = await _engine.prepareSticker(
      _engine.fingerprint,
      sticker.meta,
      pack: pack.id,
      sticker: sticker.id,
      emoji: sticker.emoji,
      id: id,
      outgoing: true,
    );
    final current = this.pack(pack.key);
    if (current != null && !current.sharedWith.contains(peer)) {
      await _change(
        pack.key,
        (pack) => pack.copyWith(sharedWith: {...pack.sharedWith, peer}),
      );
    }
    return meta;
  }

  Future<String> prepareBuiltin(BuiltinSticker sticker, String id) async =>
      _engine.prepareData(
        sticker.illustrated
            ? await loadIllustratedSticker(sticker)
            : await _engine.encodePicture(
                await drawBuiltinSticker(sticker),
                PictureFormat.sticker,
              ),
        '2psticker_${sticker.pack}--${sticker.id}.webp',
        id,
        emoji: sticker.emoji,
      );

  /// Creates an empty pack and returns its key.
  Future<String> create(String title, String author) async {
    final id = PeerMessageStore.newId();
    return _add(
      StickerPack(
        key: _newKey(),
        id: 'pack-${id.substring(0, 12)}',
        title: title,
        author: author,
      ),
    );
  }

  /// Adds a drawn picture, smaller if it would not fit.
  Future<void> addPicture(
    String key,
    Future<Uint8List> Function(int side) draw,
    String emoji,
  ) async {
    await addWebP(key, await _encode(draw), emoji);
  }

  /// Adds a picture that is a sticker already, for example an animation.
  Future<void> addWebP(String key, Uint8List webp, String emoji) async =>
      _addMeta(key, await _engine.storeSticker(webp), emoji);

  Future<Uint8List> _encode(Future<Uint8List> Function(int side) draw) async {
    for (final side in const [512, 400, 300]) {
      try {
        return await _engine.encodePicture(
          await draw(side),
          PictureFormat.sticker,
        );
      } on EngineFailure {
        // Tried smaller.
      }
    }
    return _engine.encodePicture(await draw(200), PictureFormat.sticker);
  }

  /// Adds a sticker of a message.
  Future<void> addReceived(
    String key,
    String peer,
    PeerMessage message,
    String emoji,
  ) async {
    final data = await _engine.readSticker(
      peer,
      message.file!.meta,
      outgoing: message.outgoing,
    );
    await _addMeta(key, await _engine.storeSticker(data), emoji);
  }

  Future<void> _addMeta(String key, String meta, String emoji) async {
    var added = false;
    await _change(key, (pack) {
      if (pack.stickers.length >= StickerPack.maxStickers) return pack;
      added = true;
      return pack.copyWith(
        stickers: [
          ...pack.stickers,
          (
            id: PeerMessageStore.newId().substring(0, 16),
            emoji: emoji,
            meta: meta,
          ),
        ],
      );
    });
    if (!added) {
      await _delete(meta);
      throw const EngineFailure('file');
    }
  }

  Future<void> removeSticker(String key, PackSticker sticker) async {
    await _change(
      key,
      (pack) => pack.copyWith(
        stickers: [
          for (final s in pack.stickers)
            if (s.meta != sticker.meta) s,
        ],
      ),
    );
    await _delete(sticker.meta);
  }

  Future<void> rename(String key, String title) =>
      _change(key, (pack) => pack.copyWith(title: title));

  Future<void> remove(String key) => _inOrder(() async {
    final pack = this.pack(key);
    if (pack == null) return;
    await _sealed(await _folder(), key).delete();
    if (_packs.length == 1) await _orderFile(await _folder()).delete();
    _packs = [
      for (final other in _packs)
        if (other.key != key) other,
    ];
    notifyListeners();
    for (final sticker in pack.stickers) {
      await _delete(sticker.meta);
    }
  });

  /// Installs the pack of a message and returns its title.
  Future<String> installReceived(String peer, PeerMessage message) async =>
      _install(
        await _engine.importStickers(
          peer: peer,
          meta: message.file!.meta,
          outgoing: message.outgoing,
        ),
      );

  /// Opens a received pack into temporary local sticker files for preview.
  Future<StickerPack> previewReceived(String peer, PeerMessage message) async {
    final value = await _engine.importStickers(
      peer: peer,
      meta: message.file!.meta,
      outgoing: message.outgoing,
    );
    return StickerPack(
      key: '',
      id: value['id'] as String,
      title: value['title'] as String,
      author: value['author'] as String,
      stickers: StickerPack.decodeStickers(value['stickers']),
    );
  }

  /// Keeps a previously previewed pack in this device's collection.
  Future<String> installPreview(StickerPack preview) async {
    return _add(
      StickerPack(
        key: _newKey(),
        id: preview.id,
        title: preview.title,
        author: preview.author,
        stickers: preview.stickers,
      ),
    );
  }

  /// Deletes temporary sticker files after a preview is dismissed.
  Future<void> discardPreview(StickerPack preview) async {
    for (final sticker in preview.stickers) {
      await _delete(sticker.meta);
    }
  }

  Future<String> installFile(String file) async =>
      _install(await _engine.importStickers(path: file));

  Future<String> _install(Map<String, Object?> value) async {
    final pack = StickerPack(
      key: _newKey(),
      id: value['id'] as String,
      title: value['title'] as String,
      author: value['author'] as String,
      stickers: StickerPack.decodeStickers(value['stickers']),
    );
    try {
      await _add(pack);
    } catch (_) {
      for (final sticker in pack.stickers) {
        await _delete(sticker.meta);
      }
      rethrow;
    }
    return pack.title;
  }

  /// Prepares a pack as file message [id].
  Future<String> export(StickerPack pack, String id) =>
      _engine.exportStickers(pack.toJson(), id);

  /// The pack [peer] may ask for, or null.
  StickerPack? sharedPack(String peer, String id) => _packs
      .where((pack) => pack.id == id && pack.sharedWith.contains(peer))
      .firstOrNull;

  Future<void> forget(String peer) async {
    for (final pack in _packs) {
      if (!pack.sharedWith.contains(peer)) continue;
      await _change(
        pack.key,
        (pack) => pack.copyWith(sharedWith: {...pack.sharedWith}..remove(peer)),
      );
    }
  }

  Future<String> _add(StickerPack pack) async {
    await _inOrder(() async {
      await _sealed(await _folder(), pack.key).save(pack.encode());
      _packs = [..._packs, pack];
      notifyListeners();
    });
    return pack.key;
  }

  Future<void> _change(String key, StickerPack Function(StickerPack) edit) =>
      _inOrder(() async {
        final pack = this.pack(key);
        if (pack == null) return;
        final now = edit(pack);
        if (identical(now, pack)) return;
        await _sealed(await _folder(), key).save(now.encode());
        _packs = [for (final other in _packs) other.key == key ? now : other];
        notifyListeners();
      });

  Future<void> _delete(String meta) async {
    _pictures.remove(meta);
    await _engine
        .deleteFile(_engine.fingerprint, meta, outgoing: true)
        .catchError((Object _) {});
  }

  Future<void> _inOrder(Future<void> Function() run) =>
      _order = _order.catchError((Object _) {}).then((_) => run());

  // Sorted by name is sorted by time.
  static String _newKey() =>
      '${DateTime.now().microsecondsSinceEpoch.toString().padLeft(17, '0')}'
      '-${PeerMessageStore.newId().substring(0, 8)}';
  static final _key = RegExp(r'^[0-9]{17}-[0-9a-f]{8}$');

  Future<Directory> _folder() async =>
      Directory(path.join((await _profile.directory()).path, 'sticker-packs'));

  SealedText _orderFile(Directory folder) =>
      SealedText(File(path.join(folder.path, 'order')), 'stickers/order');

  SealedText _recentFile(Directory folder) =>
      SealedText(File(path.join(folder.path, 'recent')), 'stickers/recent');

  SealedText _favoriteFile(Directory folder) => SealedText(
    File(path.join(folder.path, 'favorites')),
    'stickers/favorites',
  );

  SealedText _sealed(Directory folder, String key) =>
      SealedText(File(path.join(folder.path, key)), 'stickers/$key');
}

final _stickerName = RegExp(
  r'^2psticker_([a-z0-9_-]{1,40}?)--([a-z0-9_-]{1,40})\.webp$',
);
final _packName = RegExp(r'^2pstickerpack_[a-z0-9_-]{1,40}\.2psticker$');
final _packFileId = RegExp(r'^2pstickerpack_([a-z0-9_-]{1,40})\.2psticker$');

/// Whether a file claims to be a sticker. The engine checks what it is.
bool isSticker(String name, int size) =>
    size <= 1024 * 1024 &&
    name.startsWith('2psticker_') &&
    name.endsWith('.webp');

bool isStickerPack(String name) => _packName.hasMatch(name);

/// The ID encoded in a sticker pack attachment name, or null.
String? stickerPackFileId(String name) =>
    _packFileId.firstMatch(name)?.group(1);

/// The pack a sticker says it belongs to.
String? stickerPackId(String name) => _stickerName.firstMatch(name)?.group(1);
