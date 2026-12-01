import 'dart:io';

import 'package:flutter/services.dart';
import 'package:path/path.dart' as path;

import '../profile/preview_profile.dart';

class PeerNotifications {
  PeerNotifications(this._profile);

  static const _platform = MethodChannel('2pchat/preview_notifications');
  static final _clock = Stopwatch()..start();
  static Duration _nextNotice = Duration.zero;

  final PreviewProfile _profile;
  bool _enabled = false;
  bool get enabled => _enabled;

  Future<void> load() async {
    try {
      _enabled = await (await _marker()).exists();
    } catch (_) {
      _enabled = false;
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

  Future<void> show(String genericMessage) async {
    if (!_enabled || _clock.elapsed < _nextNotice) return;
    _nextNotice = _clock.elapsed + const Duration(seconds: 3);
    try {
      await _platform.invokeMethod<void>('show', genericMessage);
    } catch (_) {
      // The OS controls notifications independently of message delivery.
    }
  }

  Future<File> _marker() async => File(
    path.join((await _profile.directory()).path, 'peer-notifications-enabled'),
  );
}
