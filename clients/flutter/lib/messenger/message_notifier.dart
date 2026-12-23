import 'dart:async';

import 'package:flutter/widgets.dart';

import '../groups/group_text.dart';
import '../l10n/app_localizations.dart';
import '../l10n/app_locale.dart';
import '../peer/peer_notifications.dart';
import 'messenger_hub.dart';

/// Notifies about stored messages while the application is not in front, and
/// retries contacts when it returns. It lives as long as the hub: Android can
/// restart the process without a window, where no widget is ever built.
class MessageNotifier {
  MessageNotifier._(this._hub, this.settings) {
    _hub.onIncoming = _onIncoming;
    _hub.groups.onIncoming = _onGroupIncoming;
    settings.replyHandler = (peer, text) async {
      if (_hub.thread(peer) == null) return false;
      await _hub.send(peer, text);
      return true;
    };
    settings.readHandler = _markRead;
    _lifecycle = AppLifecycleListener(onStateChange: _onState);
  }

  static Future<MessageNotifier> start(MessengerHub hub) async {
    final settings = PeerNotifications(hub.profile);
    await settings.load();
    final notifier = MessageNotifier._(hub, settings);
    // Opened from its icon, with one shown by the previous process.
    if (notifier._foreground) unawaited(settings.clear());
    return notifier;
  }

  final MessengerHub _hub;
  final PeerNotifications settings;
  late final AppLifecycleListener _lifecycle;
  bool _foreground = inForeground(WidgetsBinding.instance.lifecycleState);

  void _onState(AppLifecycleState state) {
    final foreground = inForeground(state);
    if (foreground && !_foreground) {
      unawaited(_hub.nudge());
      // What it announced is in the application now. Left alone, it would look
      // like a new message once the application is in the background again.
      unawaited(settings.clear());
    }
    _foreground = foreground;
  }

  Future<bool> _markRead(String conversation) async {
    final thread = _hub.threads
        .where(
          (t) => PeerNotifications.peerConversation(t.peer) == conversation,
        )
        .firstOrNull;
    if (thread != null) {
      await _hub.markRead(thread.peer);
      return true;
    }
    final row = _hub.groups.rows
        .where((r) => PeerNotifications.groupConversation(r.id) == conversation)
        .firstOrNull;
    final last = row?.last;
    if (row == null || last == null) return false;
    await _hub.groups.read(row.id, last.id);
    return true;
  }

  void _onIncoming(String peer) {
    if (_hub.isMuted(peer)) return;
    final thread = _hub.thread(peer);
    _notify(
      peer: peer,
      title: thread?.title ?? '2PChat',
      message:
          thread?.last?.oneTime == true || thread?.last?.file?.oneTime == true
          ? ''
          : thread?.last?.text ?? '',
      conversation: PeerNotifications.peerConversation(peer),
    );
  }

  Future<void> _onGroupIncoming(String group, String event) async {
    if (group.isEmpty) {
      _notify();
      return;
    }
    final row = _hub.groups.row(group);
    if (row == null || row.muted) return;
    var message = '';
    try {
      final post = await _hub.groups.post(group, event);
      if (post != null && !post.deleted) {
        final locale = resolveAppLocale(
          preference: null,
          platformLocales: WidgetsBinding.instance.platformDispatcher.locales,
        );
        message = groupPreview(
          lookupAppLocalizations(locale),
          kind: post.kind,
          text: post.text,
          files: post.files,
        );
      }
    } catch (_) {
      // The notification can still identify the group if its post is unavailable.
    }
    _notify(
      title: row.title,
      message: message,
      conversation: PeerNotifications.groupConversation(group),
    );
  }

  void _notify({
    String peer = '',
    String title = '2PChat',
    String message = '',
    String conversation = '',
  }) {
    if (inForeground(WidgetsBinding.instance.lifecycleState)) return;
    final locale = resolveAppLocale(
      preference: null,
      platformLocales: WidgetsBinding.instance.platformDispatcher.locales,
    );
    unawaited(
      settings.show(
        genericMessage: lookupAppLocalizations(locale).notificationBody,
        peer: peer,
        title: title,
        message: message,
        conversation: conversation,
        showText: settings.showMessageTextFor(
          conversation.isNotEmpty
              ? conversation
              : PeerNotifications.peerConversation(peer),
        ),
      ),
    );
  }

  void close() {
    _hub.onIncoming = null;
    _hub.groups.onIncoming = null;
    settings.close();
    _lifecycle.dispose();
  }
}

/// A process without a window starts as detached, so it counts as background.
/// Null means the platform has not reported a state for its window yet.
bool inForeground(AppLifecycleState? state) =>
    state == null || state == AppLifecycleState.resumed;
