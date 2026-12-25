import 'dart:io';

import 'package:flutter/services.dart';

/// Android only: whether a foreground service keeps the engine connected
/// while no window is open. Other platforms keep the engine while the
/// application runs.
class BackgroundMode {
  const BackgroundMode._();

  static const _channel = MethodChannel('2pchat/engine');

  static bool get supported => Platform.isAndroid;

  static Future<bool> enabled() async =>
      supported && await _channel.invokeMethod<bool>('background') == true;

  static Future<void> setEnabled(bool enabled) =>
      _channel.invokeMethod<void>('setBackground', {'enabled': enabled});

  /// Holds the Wi-Fi multicast lock that Android needs for LAN search.
  static Future<void> setMulticast(bool enabled) async {
    if (!supported) return;
    try {
      await _channel.invokeMethod<void>('multicast', {'enabled': enabled});
    } on PlatformException {
      // Search still works on networks that deliver multicast without a lock.
    }
  }
}
