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

  /// The sealed pieces in the content of a file, each with what it is bound to.
  static List<(String, Uint8List)> pieces(String scope, List<int> content) {
    final parts = (jsonDecode(utf8.decode(content)) as List).cast<String>();
    if (parts.length > _maxParts) throw const FormatException('size');
    return [
      for (var i = 0; i < parts.length; i++)
        (
          '$scope/$i/${parts.length}',
          Uint8List.fromList(base64Decode(parts[i])),
        ),
    ];
  }

  /// The content of a file with these [pieces].
  static List<int> join(List<Uint8List> pieces) => utf8.encode(
    jsonEncode([for (final piece in pieces) base64Encode(piece)]),
  );

  /// Null if nothing readable is stored.
  Future<String?> load() async {
    try {
      if (!await file.exists() || await file.length() > 1 << 20) return null;
      final text = StringBuffer();
      for (final (at, piece) in pieces(scope, await file.readAsBytes())) {
        text.write(await _cipher.open(at, piece));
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
