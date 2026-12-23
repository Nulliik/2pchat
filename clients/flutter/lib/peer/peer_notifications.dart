import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as path;

import '../profile/preview_profile.dart';

class PeerNotifications extends ChangeNotifier {
  static const _maxConversationSettings = 1024;
  static const _platform = MethodChannel('2pchat/preview_notifications');
  static const _replyPlatform = MethodChannel('2pchat/notification_reply');
  static final _clock = Stopwatch()..start();

  /// When each conversation may notify again.
  static final _nextNotice = <String, Duration>{};

  final PreviewProfile _profile;
  bool _enabled = false;
  bool _showMessageText = false;
  bool _quickReply = false;
  final _conversationText = <String, bool>{};
  Future<void> _conversationWrites = Future.value();
  bool get enabled => _enabled;
  bool get showMessageText => _showMessageText;
  bool get quickReply => _quickReply;
  Future<bool> Function(String peer, String text)? _replyHandler;
  Future<bool> Function(String conversation)? _readHandler;
  bool _actionHandlerInstalled = false;

  PeerNotifications(this._profile);

  /// Sends a reply typed in a notification. Set it after [load]: a reply can
  /// start the process, and waits in the channel until there is a handler.
  set replyHandler(Future<bool> Function(String peer, String text) handler) {
    _replyHandler = handler;
    _handleActions();
  }

  /// Marks a conversation as read from its notice; set like [replyHandler].
  set readHandler(Future<bool> Function(String conversation) handler) {
    _readHandler = handler;
    _handleActions();
  }

  void _handleActions() {
    _replyPlatform.setMethodCallHandler((call) async {
      final arguments = call.arguments as Map<dynamic, dynamic>?;
      if (call.method == 'notificationRead') {
        final conversation = arguments?['conversation'] as String? ?? '';
        if (conversation.isEmpty) return false;
        return await _readHandler?.call(conversation) ?? false;
      }
      if (call.method != 'notificationReply') return null;
      final peer = arguments?['peer'] as String? ?? '';
      final text = (arguments?['text'] as String? ?? '').trim();
      if (!_quickReply || peer.isEmpty || text.isEmpty) return false;
      return await _replyHandler?.call(peer, text) ?? false;
    });
    _actionHandlerInstalled = true;
  }

  Future<void> load() async {
    try {
      final directory = await _profile.directory();
      _enabled = await _marker().then((file) => file.exists());
      _showMessageText = await File(
        path.join(directory.path, 'peer-notifications-show-text'),
      ).exists();
      _quickReply = await File(
        path.join(directory.path, 'peer-notifications-quick-reply'),
      ).exists();
      final conversationFile = File(
        path.join(directory.path, 'peer-notifications-conversations.json'),
      );
      try {
        if (await conversationFile.exists() &&
            await conversationFile.length() <= 64 * 1024) {
          final saved =
              jsonDecode(await conversationFile.readAsString()) as Map;
          _conversationText.clear();
          for (final entry in saved.entries) {
            if (_conversationText.length >= _maxConversationSettings) break;
            final key = entry.key;
            final value = entry.value;
            if (key is String && key.length <= 160 && value is bool) {
              _conversationText[key] = value;
            }
          }
        }
      } catch (_) {
        _conversationText.clear();
      }
    } catch (_) {
      _enabled = false;
      _showMessageText = false;
      _quickReply = false;
    }
  }

  Future<void> setShowMessageText(bool value) {
    final operation = _conversationWrites.catchError((Object _) {}).then((
      _,
    ) async {
      final previous = _showMessageText;
      final previousOverrides = Map<String, bool>.of(_conversationText);
      _showMessageText = value;
      _conversationText.removeWhere((_, shown) => shown == value);
      notifyListeners();
      try {
        await _setPreference('peer-notifications-show-text', value);
        await _writeConversationText();
      } catch (_) {
        _showMessageText = previous;
        _conversationText
          ..clear()
          ..addAll(previousOverrides);
        notifyListeners();
        try {
          await _writeConversationText();
          await _setPreference('peer-notifications-show-text', previous);
        } catch (_) {
          // Keep the original save error; the in-memory state is restored.
        }
        rethrow;
      }
    });
    _conversationWrites = operation;
    return operation;
  }

  static String peerConversation(String peer) => 'peer:$peer';
  static String groupConversation(String group) => 'group:$group';

  bool showMessageTextFor(String conversation) =>
      _conversationText[conversation] ?? _showMessageText;

  /// Stores only a difference from the application-wide setting.
  Future<void> setShowMessageTextFor(String conversation, bool value) {
    if (conversation.isEmpty || conversation.length > 160) {
      throw ArgumentError.value(conversation, 'conversation');
    }
    final operation = _conversationWrites.catchError((Object _) {}).then((
      _,
    ) async {
      final previous = _conversationText[conversation];
      if (previous == null &&
          value != _showMessageText &&
          _conversationText.length >= _maxConversationSettings) {
        throw StateError('too many conversation notification settings');
      }
      if (value == _showMessageText) {
        _conversationText.remove(conversation);
      } else {
        _conversationText[conversation] = value;
      }
      notifyListeners();
      try {
        await _writeConversationText();
      } catch (_) {
        if (previous == null) {
          _conversationText.remove(conversation);
        } else {
          _conversationText[conversation] = previous;
        }
        notifyListeners();
        rethrow;
      }
    });
    _conversationWrites = operation;
    return operation;
  }

  /// Forgets the per-conversation override when its peer is removed.
  Future<void> forgetConversation(String conversation) {
    if (conversation.isEmpty || conversation.length > 160) {
      throw ArgumentError.value(conversation, 'conversation');
    }
    final operation = _conversationWrites.catchError((Object _) {}).then((
      _,
    ) async {
      final previous = _conversationText.remove(conversation);
      if (previous == null) return;
      notifyListeners();
      try {
        await _writeConversationText();
      } catch (_) {
        _conversationText[conversation] = previous;
        notifyListeners();
        rethrow;
      }
    });
    _conversationWrites = operation;
    return operation;
  }

  Future<void> _writeConversationText() async {
    final snapshot = Map<String, bool>.of(_conversationText);
    final encoded = jsonEncode(snapshot);
    if (utf8.encode(encoded).length > 64 * 1024) {
      throw StateError('conversation notification settings are too large');
    }
    final file = File(
      path.join(
        (await _profile.directory()).path,
        'peer-notifications-conversations.json',
      ),
    );
    final temporary = File('${file.path}.tmp');
    await temporary.writeAsString(encoded, flush: true);
    try {
      await temporary.rename(file.path);
    } catch (_) {
      if (await temporary.exists()) await temporary.delete();
      rethrow;
    }
  }

  Future<void> setQuickReply(bool value) async {
    final previous = _quickReply;
    _quickReply = value;
    notifyListeners();
    try {
      await _setPreference('peer-notifications-quick-reply', value);
    } catch (_) {
      _quickReply = previous;
      notifyListeners();
      rethrow;
    }
  }

  Future<void> _setPreference(String name, bool value) async {
    final file = File(path.join((await _profile.directory()).path, name));
    if (value) {
      await file.create(recursive: true);
    } else if (await file.exists()) {
      await file.delete();
    }
  }

  Future<bool> setEnabled(bool value) async {
    final marker = await _marker();
    if (value) {
      if (await _platform.invokeMethod<bool>('enable') != true) return false;
      await marker.create(recursive: true);
    } else {
      if (await marker.exists()) await marker.delete();
      _enabled = false;
      notifyListeners();
      await _platform.invokeMethod<void>('disable');
    }
    _enabled = value;
    notifyListeners();
    return true;
  }

  Future<void> show({
    required String genericMessage,
    required String peer,
    required String title,
    required String message,
    String conversation = '',
    bool? showText,
  }) async {
    final now = _clock.elapsed;
    _nextNotice.removeWhere((_, next) => next <= now);
    if (!_enabled || _nextNotice.containsKey(conversation)) return;
    _nextNotice[conversation] = now + const Duration(seconds: 3);
    final shouldShowText =
        (showText ??
            showMessageTextFor(
              conversation.isNotEmpty ? conversation : peerConversation(peer),
            )) &&
        message.isNotEmpty;
    try {
      await _platform.invokeMethod<void>('show', {
        'generic': genericMessage,
        'peer': peer,
        'conversation': conversation,
        'title': title,
        'message': shouldShowText ? message : genericMessage,
        'showText': shouldShowText,
        'quickReply': _quickReply && message.isNotEmpty,
      });
    } catch (_) {
      // The OS controls notifications independently of message delivery.
    }
  }

  /// Takes back the notifications that are shown, if any.
  Future<void> clear() async {
    if (!_enabled) return;
    try {
      await _platform.invokeMethod<void>('clear');
    } catch (_) {
      // It stays until the user dismisses it.
    }
  }

  void close() {
    if (_actionHandlerInstalled) {
      _replyPlatform.setMethodCallHandler(null);
      _actionHandlerInstalled = false;
    }
    _replyHandler = null;
    _readHandler = null;
    super.dispose();
  }

  Future<File> _marker() async => File(
    path.join((await _profile.directory()).path, 'peer-notifications-enabled'),
  );
}
