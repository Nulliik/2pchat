import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../engine/engine_service.dart';
import '../l10n/app_localizations.dart';
import '../peer/peer_route_labels.dart';
import 'known_addresses.dart';
import 'messenger_hub.dart';
import 'presence_text.dart';

/// Shows how a contact is connected now, and when each address was last tried.
Future<void> showNetworkState(
  BuildContext context,
  MessengerHub hub,
  String peer,
) => showDialog<void>(
  context: context,
  builder: (_) => _NetworkState(hub: hub, peer: peer),
);

/// An address of the list; [attempt] is null while it was not tried.
typedef _Row = ({KnownAddress address, DialAttempt? attempt});

class _NetworkState extends StatefulWidget {
  const _NetworkState({required this.hub, required this.peer});

  final MessengerHub hub;
  final String peer;

  @override
  State<_NetworkState> createState() => _NetworkStateState();
}

class _NetworkStateState extends State<_NetworkState> {
  static const _refresh = Duration(seconds: 2);

  List<DialAttempt> _attempts = const [];
  bool _loaded = false;
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final attempts = await widget.hub.engine.attempts(widget.peer);
      if (!mounted) return;
      setState(() => _attempts = attempts);
    } on EngineFailure {
      // The engine is restarting; what was read stays.
    }
    if (!mounted) return;
    setState(() => _loaded = true);
    _timer = Timer(_refresh, _load);
  }

  /// The tried addresses with their ports, the newest first, then the others.
  List<_Row> _rows() {
    final tried = <_Row>[
      for (final attempt in _attempts)
        if (shownAddresses([attempt.endpoint]).firstOrNull case final address?)
          (address: address, attempt: attempt),
    ];
    final endpoints = {for (final row in tried) row.address.endpoint};
    return [
      ...tried,
      for (final address in shownAddresses(
        widget.hub.knownAddresses(widget.peer),
      ))
        if (!endpoints.contains(address.endpoint))
          (address: address, attempt: null),
    ];
  }

  String _time(DateTime time) {
    final format = MaterialLocalizations.of(context);
    final clock = format.formatTimeOfDay(
      TimeOfDay.fromDateTime(time),
      alwaysUse24HourFormat: MediaQuery.alwaysUse24HourFormatOf(context),
    );
    return DateUtils.isSameDay(time, DateTime.now())
        ? clock
        : '${format.formatShortDate(time)} $clock';
  }

  String _outcome(AppLocalizations strings, DialAttempt? attempt) {
    if (attempt == null) return strings.attemptNone;
    final time = _time(attempt.at);
    return switch (attempt.outcome) {
      DialOutcome.running => strings.attemptRunning(time),
      DialOutcome.connected => strings.attemptConnected(time),
      DialOutcome.silent => strings.attemptSilent(time),
      DialOutcome.refused => strings.attemptRefused(time),
      DialOutcome.unreachable => strings.attemptUnreachable(time),
      DialOutcome.rejected => strings.attemptRejected(time),
      DialOutcome.stopped => strings.attemptStopped(time),
    };
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([widget.hub, widget.hub.network]),
    builder: (context, _) {
      final strings = AppLocalizations.of(context);
      final theme = Theme.of(context);
      final colors = theme.colorScheme;
      final hint = theme.textTheme.bodySmall?.copyWith(
        color: colors.onSurfaceVariant,
      );
      final missing = widget.hub.missingRoute(widget.peer);
      final status = widget.hub.engine.peer(widget.peer);
      // As in the title of the chat: a stalled session is no connection.
      final presence = status?.stalled ?? false
          ? PeerPresence.connecting
          : status?.presence ?? PeerPresence.offline;
      final rows = _rows();
      return AlertDialog(
        title: Text(strings.networkState),
        scrollable: true,
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              missing != null
                  ? strings.contactRouteMissing(
                      peerRouteLabel(strings, missing),
                    )
                  : presenceText(
                      context,
                      presence: presence,
                      typing: false,
                      lastSeen: status?.lastSeen,
                      route: status?.route,
                    ),
              key: const ValueKey('network-state-now'),
              style: theme.textTheme.titleMedium?.copyWith(
                color: missing == null ? null : colors.error,
              ),
            ),
            const SizedBox(height: 8),
            for (final (:address, :attempt) in rows)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: Row(
                  children: [
                    Icon(
                      addressIcon(address.kind),
                      color: colors.onSurfaceVariant,
                    ),
                    const SizedBox(width: 14),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            addressLabel(strings, address.kind),
                            style: hint,
                          ),
                          Text(
                            address.endpoint,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.bodyLarge,
                          ),
                          Text(
                            _outcome(strings, attempt),
                            style: switch (attempt?.outcome) {
                              DialOutcome.connected => hint?.copyWith(
                                color: Colors.green.shade600,
                              ),
                              DialOutcome.silent ||
                              DialOutcome.refused ||
                              DialOutcome.unreachable ||
                              DialOutcome.rejected => hint?.copyWith(
                                color: colors.error,
                              ),
                              _ => hint,
                            },
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            if (_loaded) ...[
              const SizedBox(height: 8),
              Text(
                rows.isEmpty
                    ? strings.networkStateEmpty
                    : strings.networkStateHint,
                style: hint,
              ),
            ],
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(MaterialLocalizations.of(context).closeButtonLabel),
          ),
        ],
      );
    },
  );
}
