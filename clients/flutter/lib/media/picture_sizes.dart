import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

/// Sizes of pictures already shown in chats, so that one coming back into
/// view takes its place at once and the messages around it do not move.
abstract final class PictureSizes {
  static final _known = <String, Size>{};

  /// The size of the picture kept as [id], if it was measured.
  static Size? of(String id) => _known[id];

  /// Measures [bytes] from their header, without decoding the picture.
  static Future<void> learn(String id, Uint8List bytes) async {
    if (_known.containsKey(id)) return;
    try {
      final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
      try {
        final descriptor = await ui.ImageDescriptor.encoded(buffer);
        try {
          if (descriptor.width <= 0 || descriptor.height <= 0) return;
          if (_known.length >= 2000) _known.clear();
          _known[id] = Size(
            descriptor.width.toDouble(),
            descriptor.height.toDouble(),
          );
        } finally {
          descriptor.dispose();
        }
      } finally {
        buffer.dispose();
      }
    } catch (_) {
      // Not a picture this platform reads; it is shown as it comes.
    }
  }

  /// Where a picture kept as [id] is shown in [box], as large as fits.
  static Size? shown(String id, Size box) => switch (_known[id]) {
    final natural? => applyBoxFit(BoxFit.contain, natural, box).destination,
    null => null,
  };
}

/// Pictures of chats shown lately, so that one scrolled back into view is not
/// read from the sealed store and decoded once more. Kept only in memory, at
/// most [limit] bytes, and dropped when the profile closes.
abstract final class ShownPictures {
  static const limit = 48 * 1024 * 1024;

  // The oldest first.
  static final _kept = <String, Uint8List>{};
  static var _size = 0;

  static Uint8List? of(String id) {
    final bytes = _kept.remove(id);
    if (bytes != null) _kept[id] = bytes;
    return bytes;
  }

  static void keep(String id, Uint8List bytes) {
    if (bytes.length > limit ~/ 4) return;
    if (_kept.remove(id) case final old?) _size -= old.length;
    _kept[id] = bytes;
    _size += bytes.length;
    while (_size > limit) {
      final oldest = _kept.keys.first;
      _size -= _kept.remove(oldest)!.length;
    }
  }

  static void clear() {
    _kept.clear();
    _size = 0;
  }
}
