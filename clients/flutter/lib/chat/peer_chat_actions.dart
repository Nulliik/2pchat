import 'package:material_ui/material_ui.dart';

import '../l10n/app_localizations.dart';
import '../messenger/messenger_hub.dart';

enum PeerChatDeletionOutcome {
  cancelled,
  deleted,
  deletedWithWarnings,
  historyClearedContactRetained,
  failed,
}

Future<bool> confirmAndClearPeerHistory(
  BuildContext context, {
  required String peer,
  required Future<HistoryClearResult> Function(String peer) clearHistory,
}) async {
  final strings = AppLocalizations.of(context);
  final confirmed = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text(strings.contactClear),
      content: Text(strings.contactClearHint),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context, false),
          child: Text(strings.cancel),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(context, true),
          child: Text(strings.contactClear),
        ),
      ],
    ),
  );
  if (confirmed != true || !context.mounted) return false;
  try {
    final result = await clearHistory(peer);
    if (!result.complete && context.mounted) {
      _showError(context, strings.historyClearPartialError);
    }
    return true;
  } on HistoryClearException {
    if (context.mounted) _showError(context, strings.historyClearPartialError);
    return true;
  } catch (_) {
    if (context.mounted) _showError(context, strings.contactsError);
    return false;
  }
}

Future<PeerChatDeletionOutcome> confirmAndDeletePeerChat(
  BuildContext context, {
  required String peer,
  required Future<ChatDeletionResult> Function(String peer) deleteChat,
  required Future<bool> Function(String peer) removeSavedState,
  required Future<void> Function(String peer) removeNotificationOverride,
  required ValueChanged<String> onDeleted,
}) async {
  final strings = AppLocalizations.of(context);
  final confirmed = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text(strings.contactDeleteChat),
      content: Text(strings.contactDeleteChatHint),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context, false),
          child: Text(strings.cancel),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(context, true),
          child: Text(strings.contactDeleteChat),
        ),
      ],
    ),
  );
  if (confirmed != true || !context.mounted) {
    return PeerChatDeletionOutcome.cancelled;
  }

  late final ChatDeletionResult result;
  try {
    result = await deleteChat(peer);
  } on ChatDeletionException catch (error) {
    if (error.contactRemoved) {
      if (context.mounted) onDeleted(peer);
      await _tryRemoveSavedState(removeSavedState, peer);
      await _tryRemoveNotificationOverride(removeNotificationOverride, peer);
      if (context.mounted) {
        _showError(context, strings.contactDeletePartialError);
      }
      return PeerChatDeletionOutcome.deletedWithWarnings;
    }
    if (!context.mounted) return PeerChatDeletionOutcome.failed;
    _showError(
      context,
      error.historyCleared
          ? strings.contactDeleteAfterHistoryError
          : strings.contactsError,
    );
    return error.historyCleared
        ? PeerChatDeletionOutcome.historyClearedContactRetained
        : PeerChatDeletionOutcome.failed;
  } catch (_) {
    if (context.mounted) _showError(context, strings.contactsError);
    return PeerChatDeletionOutcome.failed;
  }

  if (!result.contactRemoved) {
    if (context.mounted) {
      _showError(
        context,
        result.historyCleared
            ? strings.contactDeleteAfterHistoryError
            : strings.contactsError,
      );
    }
    return result.historyCleared
        ? PeerChatDeletionOutcome.historyClearedContactRetained
        : PeerChatDeletionOutcome.failed;
  }

  onDeleted(peer);
  final savedStateRemoved = await _tryRemoveSavedState(removeSavedState, peer);
  final notificationOverrideRemoved = await _tryRemoveNotificationOverride(
    removeNotificationOverride,
    peer,
  );

  final complete =
      result.complete && savedStateRemoved && notificationOverrideRemoved;
  if (!complete && context.mounted) {
    _showError(context, strings.contactDeletePartialError);
  }
  return complete
      ? PeerChatDeletionOutcome.deleted
      : PeerChatDeletionOutcome.deletedWithWarnings;
}

Future<bool> _tryRemoveSavedState(
  Future<bool> Function(String peer) removeSavedState,
  String peer,
) async {
  try {
    return await removeSavedState(peer);
  } catch (_) {
    return false;
  }
}

Future<bool> _tryRemoveNotificationOverride(
  Future<void> Function(String peer) removeNotificationOverride,
  String peer,
) async {
  try {
    await removeNotificationOverride(peer);
    return true;
  } catch (_) {
    return false;
  }
}

void _showError(BuildContext context, String text) {
  ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(text)));
}
