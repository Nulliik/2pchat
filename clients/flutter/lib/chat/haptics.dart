import 'dart:async';

import 'package:flutter/services.dart';

/// Touch feedback for what the user does, as the Kotlin client gives it.
/// Phones feel it; desktops have nothing to feel and ignore it.
abstract final class Haptics {
  /// A choice: a reaction, a copy, a jump to a message.
  static void select() => unawaited(HapticFeedback.selectionClick());

  /// Something done: a message sent, a swipe far enough to answer.
  static void done() => unawaited(HapticFeedback.lightImpact());

  /// A menu opened by holding, or something removed.
  static void press() => unawaited(HapticFeedback.mediumImpact());
}
