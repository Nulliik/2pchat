import 'dart:io';

import 'package:flutter/services.dart';

import '../peer/native_peer_api.dart';
import 'engine_native.dart';

/// Failures to load the library come as an [EngineFailure] with their own code;
/// any other [Error] is a fault of this application.
String engineFailureCode(Object error) {
  if (error is EngineFailure) return error.code;
  if (error is PeerFailure) return error.code;
  if (error is PlatformException) {
    final details = error.details;
    if (details is Map && details['diagnosticCode'] is String) {
      return details['diagnosticCode'] as String;
    }
    return error.code;
  }
  if (error is MissingPluginException) return 'missing-plugin';
  if (error is FileSystemException) return 'storage';
  if (error is TypeError || error is FormatException) return 'invalid-response';
  return 'unexpected';
}
