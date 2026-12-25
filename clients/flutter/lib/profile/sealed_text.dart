import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import '../peer/history_cipher.dart';

/// A text file sealed with DPAPI or Keystore.
class SealedText {
  const SealedText(this.file, this.scope);

  final File file;

  /// Bound to every piece with its position, so pieces cannot be mixed.
  final String scope;

  static const _cipher = HistoryCipher();
  // The sealing service takes short texts.
  static const _piece = 3000;
  static const _maxParts = 200;

  /// Null if nothing readable is stored.
  Future<String?> load() async {
    try {
      if (!await file.exists() || await file.length() > 1 << 20) return null;
      final parts = (jsonDecode(await file.readAsString()) as List)
          .cast<String>();
      if (parts.length > _maxParts) return null;
      final text = StringBuffer();
      for (var i = 0; i < parts.length; i++) {
        text.write(
          await _cipher.open(
            '$scope/$i/${parts.length}',
            Uint8List.fromList(base64Decode(parts[i])),
          ),
        );
      }
      return text.toString();
    } catch (_) {
      return null;
    }
  }

  Future<void> save(String text) async {
    // A character takes up to four bytes; pieces end at whole characters.
    final pieces = <String>[];
    for (var start = 0; start < text.length;) {
      var end = (start + _piece).clamp(0, text.length);
      if (end < text.length && _isLowSurrogate(text.codeUnitAt(end))) end--;
      pieces.add(text.substring(start, end));
      start = end;
    }
    if (pieces.length > _maxParts) throw ArgumentError('size');
    final sealed = [
      for (var i = 0; i < pieces.length; i++)
        base64Encode(
          await _cipher.seal(
            '$scope/$i/${pieces.length}',
            pieces[i],
            create: true,
          ),
        ),
    ];
    await file.parent.create(recursive: true);
    final tmp = File('${file.path}.tmp');
    await tmp.writeAsString(jsonEncode(sealed), flush: true);
    await tmp.rename(file.path);
  }

  Future<void> delete() async {
    if (await file.exists()) await file.delete();
  }

  static bool _isLowSurrogate(int unit) => unit & 0xfc00 == 0xdc00;
}

/// A file name for a fingerprint. Hexadecimal: file names may ignore case,
/// Base64 does not.
String fingerprintFileName(String peer) => [
  for (final byte in base64Decode(peer)) byte.toRadixString(16).padLeft(2, '0'),
].join();
