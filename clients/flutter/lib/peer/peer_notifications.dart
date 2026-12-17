import 'dart:io';

import 'package:flutter/services.dart';
import 'package:path/path.dart' as path;

import '../profile/preview_profile.dart';

class PeerNotifications {
  static const _platform = MethodChannel('2pchat/preview_notifications');
  static const _replyPlatform = MethodChannel('2pchat/notification_reply');
  static final _clock = Stopwatch()..start();
  static Duration _nextNotice = Duration.zero;

  final PreviewProfile _profile;
  bool _enabled = false;
  bool _showMessageText = false;
  bool _quickReply = false;
  bool get enabled => _enabled;
  bool get showMessageText => _showMessageText;
  bool get quickReply => _quickReply;
  Future<bool> Function(String peer, String text)? replyHandler;
  bool _replyHandlerInstalled = false;

  PeerNotifications(this._profile) {
    _replyPlatform.setMethodCallHandler((call) async {
      if (call.method != 'notificationReply') return null;
      final arguments = call.arguments as Map<dynamic, dynamic>?;
      final peer = arguments?['peer'] as String? ?? '';
      final text = (arguments?['text'] as String? ?? '').trim();
      if (!_quickReply || peer.isEmpty || text.isEmpty) return false;
      return await replyHandler?.call(peer, text) ?? false;
    });
    _replyHandlerInstalled = true;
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
    } catch (_) {
      _enabled = false;
      _showMessageText = false;
      _quickReply = false;
    }
  }

  Future<void> setShowMessageText(bool value) async {
    _showMessageText = value;
    await _setPreference('peer-notifications-show-text', value);
  }

  Future<void> setQuickReply(bool value) async {
    _quickReply = value;
    await _setPreference('peer-notifications-quick-reply', value);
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
      await _platform.invokeMethod<void>('disable');
    }
    _enabled = value;
    return true;
  }

  Future<void> show({
    required String genericMessage,
    required String peer,
    required String title,
    required String message,
  }) async {
    if (!_enabled || _clock.elapsed < _nextNotice) return;
    _nextNotice = _clock.elapsed + const Duration(seconds: 3);
    try {
      await _platform.invokeMethod<void>('show', {
        'generic': genericMessage,
        'peer': peer,
        'title': title,
        'message': _showMessageText && message.isNotEmpty
            ? message
            : genericMessage,
        'showText': _showMessageText && message.isNotEmpty,
        'quickReply': _quickReply && message.isNotEmpty,
      });
    } catch (_) {
      // The OS controls notifications independently of message delivery.
    }
  }

  void close() {
    if (_replyHandlerInstalled) {
      _replyPlatform.setMethodCallHandler(null);
      _replyHandlerInstalled = false;
    }
    replyHandler = null;
  }

  Future<File> _marker() async => File(
    path.join((await _profile.directory()).path, 'peer-notifications-enabled'),
  );
}
