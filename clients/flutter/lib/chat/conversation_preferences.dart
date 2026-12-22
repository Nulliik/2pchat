import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as path;

import '../profile/preview_profile.dart';
import '../profile/sealed_text.dart';

/// Local presentation state for one open profile.
class ConversationPreferences extends ChangeNotifier {
  ConversationPreferences(this._profile, {this.owner, this.onSaveError});

  final PreviewProfile? _profile;
  final String? owner;
  final VoidCallback? onSaveError;
  late final _folder = _profile?.directory().then(
    (root) => Directory(path.join(root.path, 'conversation-preferences')),
  );
  final _drafts = <String, String>{};
  final _presentDrafts = <String>{};
  final _pinned = <String>{};
  final _dirty = <String, String>{};
  Timer? _delay;
  Future<void> _writes = Future.value();
  bool _closed = false;
  late final _loaded = _load();

  static String localKey(int id) => 'local-$id';
  static String groupKey(String group) => 'group-$group';
  static String peerKey(String peer) => 'peer-${fingerprintFileName(peer)}';

  bool hasDraft(String key) => _presentDrafts.contains(key);
  bool isPinned(String key) => _pinned.contains(key);

  Future<void> load() => _loaded;

  Future<void> _load() async {
    try {
      final folder = await _folder;
      if (folder == null || !await folder.exists()) return;
      final names = await folder
          .list(followLinks: false)
          .where((entry) => entry is File)
          .map((entry) => path.basename(entry.path))
          .toList();
      if (_closed) return;
      for (final name in names) {
        final key = path.basenameWithoutExtension(name);
        if (name.endsWith('.draft') && !_drafts.containsKey(key)) {
          _presentDrafts.add(key);
        } else if (name.endsWith('.pin')) {
          _pinned.add(key);
        }
      }
      notifyListeners();
    } on FileSystemException {
      // Preferences can be used in memory while their directory is unavailable.
    }
  }

  Future<String> draft(String key) async {
    if (_drafts[key] case final text?) return text;
    final folder = await _folder;
    final saved = folder == null ? null : await _draftFile(folder, key).load();
    return _drafts.putIfAbsent(key, () => saved ?? '');
  }

  void updateDraft(String key, String text) {
    if (_closed || _drafts[key] == text) return;
    _drafts[key] = text;
    final changed = text.trim().isEmpty
        ? _presentDrafts.remove(key)
        : _presentDrafts.add(key);
    if (changed) notifyListeners();
    if (_profile == null) return;
    _dirty[key] = text;
    _delay?.cancel();
    _delay = Timer(const Duration(milliseconds: 300), flush);
  }

  void clearDraftIf(String key, String submitted) {
    if (_drafts[key] == submitted) {
      updateDraft(key, '');
      unawaited(flush());
    }
  }

  Future<void> flush() {
    _delay?.cancel();
    if (_dirty.isEmpty) return _writes;
    final pending = Map.of(_dirty);
    _dirty.clear();
    for (final entry in pending.entries) {
      unawaited(
        _write((folder) async {
          final file = _draftFile(folder, entry.key);
          if (entry.value.trim().isEmpty) {
            await file.delete();
          } else {
            await file.save(entry.value);
          }
        }),
      );
    }
    return _writes;
  }

  Future<void> setPinned(String key, bool pinned) async {
    await load();
    if (_closed) return;
    final saved = await _write((folder) async {
      final marker = File(path.join(folder.path, '$key.pin'));
      if (pinned) {
        await marker.create(recursive: true);
      } else if (await marker.exists()) {
        await marker.delete();
      }
    });
    if (!saved || _closed) return;
    pinned ? _pinned.add(key) : _pinned.remove(key);
    notifyListeners();
  }

  Future<bool> removeConversation(String key) async {
    await load();
    if (_closed) return false;
    await flush();
    final removed = await _write((folder) async {
      for (final suffix in ['.draft', '.pin']) {
        final file = File(path.join(folder.path, '$key$suffix'));
        if (await file.exists()) await file.delete();
      }
    });
    if (!removed || _closed) return false;
    _drafts.remove(key);
    _presentDrafts.remove(key);
    _pinned.remove(key);
    notifyListeners();
    return true;
  }

  SealedText _draftFile(Directory folder, String key) => SealedText(
    File(path.join(folder.path, '$key.draft')),
    'conversation-draft-v1/${key.startsWith('local-') ? 'local' : owner}/$key',
  );

  Future<bool> _write(Future<void> Function(Directory) operation) {
    final next = _writes.then((_) async {
      try {
        if (await _folder case final folder?) await operation(folder);
        return true;
      } catch (_) {
        if (!_closed) onSaveError?.call();
        return false;
      }
    });
    _writes = next.then<void>((_) {});
    return next;
  }

  Future<void> prepareForErase() {
    _closed = true;
    _delay?.cancel();
    _dirty.clear();
    return _writes;
  }

  @override
  void dispose() {
    unawaited(flush());
    _closed = true;
    super.dispose();
  }
}
