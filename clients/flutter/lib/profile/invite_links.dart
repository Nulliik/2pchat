import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Invitation links that the system opened with this application, and the
/// scanner that reads them from a QR code.
class InviteLinks extends ChangeNotifier {
  InviteLinks._();

  static final instance = InviteLinks._();

  static const _channel = MethodChannel('2pchat/invite');

  static bool get supported => Platform.isAndroid || Platform.isWindows;

  /// Whether this device can scan a QR code.
  static bool get canScan => debugCanScan ?? Platform.isAndroid;

  @visibleForTesting
  static bool? debugCanScan;

  /// Notifies listeners when a link was opened from now on. One that came
  /// earlier waits in [take].
  void listen() {
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'opened') notifyListeners();
    });
  }

  /// The link opened last, once.
  Future<String?> take() async {
    try {
      return await _channel.invokeMethod<String>('take');
    } on PlatformException {
      return null;
    } on MissingPluginException {
      return null;
    }
  }

  /// The text of the scanned code; null when the user went back.
  Future<String?> scan() => _channel.invokeMethod<String>('scan');
}

/// One opening of a link: opening the same link again is a new one.
class OpenedInvite {
  OpenedInvite(this.link);

  final String link;
}
