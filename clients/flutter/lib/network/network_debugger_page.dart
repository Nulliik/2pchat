import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../l10n/app_localizations.dart';
import '../messenger/file_transfer_files.dart' show saveTextFile;
import '../messenger/messenger_hub.dart';
import '../peer/peer_route_labels.dart';
import '../peer/peer_routes.dart';

/// Network diagnostics avoid recording addresses, peer identities, or message data.
class NetworkDebuggerPage extends StatefulWidget {
  const NetworkDebuggerPage({super.key, required this.hub});

  final MessengerHub hub;

  static Future<void> open(BuildContext context, MessengerHub hub) =>
      Navigator.of(context).push<void>(
        MaterialPageRoute(builder: (_) => NetworkDebuggerPage(hub: hub)),
      );

  @override
  State<NetworkDebuggerPage> createState() => _NetworkDebuggerPageState();
}

class _NetworkDebuggerPageState extends State<NetworkDebuggerPage> {
  static const _timeout = Duration(seconds: 5);
  static const _targets = <(String, int)>[('1.1.1.1', 443), ('8.8.8.8', 443)];
  final List<String> _logs = [];
  final List<_DiagnosticResult> _results = [];
  bool _testing = false;
  bool _hasTested = false;

  void _log(String text) {
    if (!mounted) return;
    setState(() {
      _logs.insert(0, '${DateTime.now().toIso8601String()}  $text');
      if (_logs.length > 200) _logs.removeRange(200, _logs.length);
    });
  }

  Future<void> _test() async {
    if (_testing) return;
    setState(() {
      _testing = true;
      _hasTested = false;
      _results.clear();
    });
    _log('Network test started');
    for (final route in PeerRoute.values) {
      final status = widget.hub.routeStatus(route);
      final state = status == null
          ? _DiagnosticState.inactive
          : status.ready
          ? _DiagnosticState.success
          : status.failed
          ? _DiagnosticState.failure
          : _DiagnosticState.pending;
      _addResult(
        _DiagnosticResult(
          label: peerRouteLabel(AppLocalizations.of(context), route),
          detail: _routeDetail(route, status),
          state: state,
          icon: route == PeerRoute.direct
              ? Icons.hub_rounded
              : route == PeerRoute.yggdrasil
              ? Icons.device_hub_rounded
              : Icons.security_rounded,
        ),
      );
      _log(
        '${peerRouteLabel(AppLocalizations.of(context), route)}: ${_stateName(state)}',
      );
    }
    for (final line in widget.hub.contactDiagnostics()) {
      _log(line);
    }
    for (final (host, port) in _targets) {
      final clock = Stopwatch()..start();
      try {
        final proxy = widget.hub.network.proxy;
        if (proxy.isNotEmpty) {
          await widget.hub.network
              .checkProxyTarget(host, port)
              .timeout(_timeout);
        } else {
          final socket = await SecureSocket.connect(
            host,
            port,
            timeout: _timeout,
          );
          socket.destroy();
        }
        final elapsed = clock.elapsedMilliseconds;
        _addResult(
          _DiagnosticResult(
            label: host,
            detail: '$elapsed ms',
            state: _DiagnosticState.success,
            icon: Icons.public_rounded,
          ),
        );
        _log('$host:$port reachable ($elapsed ms)');
      } catch (error) {
        final detail = _safeError(error);
        _addResult(
          _DiagnosticResult(
            label: host,
            detail: detail,
            state: _DiagnosticState.failure,
            icon: Icons.public_rounded,
          ),
        );
        _log('$host:$port failed ($detail)');
      }
    }
    if (!mounted) return;
    setState(() {
      _testing = false;
      _hasTested = true;
    });
  }

  void _addResult(_DiagnosticResult result) {
    if (mounted) setState(() => _results.add(result));
  }

  String _routeDetail(PeerRoute route, RouteStatus? status) {
    if (status == null) return 'Stopped';
    if (status.ready) {
      if (route == PeerRoute.direct && status.endpoint != null) {
        return '${status.endpoint} · ${AppLocalizations.of(context).networkReady}';
      }
      return AppLocalizations.of(context).networkReady;
    }
    if (status.failed) return AppLocalizations.of(context).networkFailed;
    return AppLocalizations.of(context).networkTesting;
  }

  String _stateName(_DiagnosticState state) => switch (state) {
    _DiagnosticState.success => 'ready',
    _DiagnosticState.failure => 'failed',
    _DiagnosticState.pending => 'starting',
    _DiagnosticState.inactive => 'stopped',
  };

  int get _successfulResults => _results
      .where((result) => result.state == _DiagnosticState.success)
      .length;

  int get _failedResults => _results
      .where((result) => result.state == _DiagnosticState.failure)
      .length;

  String get _report => _logs.isEmpty ? '' : '${_logs.reversed.join('\n')}\n';

  Future<void> _copy() async {
    final strings = AppLocalizations.of(context);
    if (_logs.isEmpty) return;
    await Clipboard.setData(ClipboardData(text: _report));
    if (mounted) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(strings.networkLogsCopied)));
    }
  }

  Future<void> _export() async {
    if (_logs.isEmpty) return;
    final strings = AppLocalizations.of(context);
    try {
      await saveTextFile('2pchat-network-log.txt', _report);
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(strings.networkLogsExported)));
      }
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              '${strings.networkLogsExportFailed}: ${_safeError(error)}',
            ),
          ),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final strings = AppLocalizations.of(context);
    return Scaffold(
      appBar: AppBar(title: Text(strings.networkDebugger)),
      body: Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 720),
          child: ListView(
            padding: const EdgeInsets.all(16),
            children: [
              if (_results.isNotEmpty || _testing) ...[
                _TestSummaryCard(
                  results: _results,
                  testing: _testing,
                  hasTested: _hasTested,
                  successful: _successfulResults,
                  failed: _failedResults,
                ),
                const SizedBox(height: 12),
              ],
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Text(strings.networkTestHint),
                      const SizedBox(height: 12),
                      FilledButton.icon(
                        icon: const Icon(Icons.network_check_rounded),
                        onPressed: _testing ? null : _test,
                        label: Text(
                          _testing
                              ? strings.networkTesting
                              : strings.networkTest,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 12),
              Text(
                strings.networkLogs,
                style: Theme.of(context).textTheme.titleMedium,
              ),
              Wrap(
                spacing: 8,
                children: [
                  IconButton(
                    tooltip: strings.copy,
                    onPressed: _logs.isEmpty ? null : _copy,
                    icon: const Icon(Icons.copy_rounded),
                  ),
                  IconButton(
                    tooltip: strings.export,
                    onPressed: _logs.isEmpty ? null : _export,
                    icon: const Icon(Icons.ios_share_rounded),
                  ),
                  IconButton(
                    tooltip: strings.clear,
                    onPressed: _logs.isEmpty
                        ? null
                        : () => setState(_logs.clear),
                    icon: const Icon(Icons.delete_sweep_outlined),
                  ),
                ],
              ),
              Card(
                clipBehavior: Clip.antiAlias,
                child: _logs.isEmpty
                    ? Padding(
                        padding: const EdgeInsets.all(20),
                        child: Text(strings.networkLogsEmpty),
                      )
                    : SelectionArea(
                        child: Padding(
                          padding: const EdgeInsets.all(16),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              for (final line in _logs)
                                Padding(
                                  padding: const EdgeInsets.only(bottom: 8),
                                  child: Text(
                                    line,
                                    style: Theme.of(context)
                                        .textTheme
                                        .bodySmall,
                                  ),
                                ),
                            ],
                          ),
                        ),
                      ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

enum _DiagnosticState { success, failure, pending, inactive }

class _DiagnosticResult {
  const _DiagnosticResult({
    required this.label,
    required this.detail,
    required this.state,
    required this.icon,
  });

  final String label;
  final String detail;
  final _DiagnosticState state;
  final IconData icon;
}

class _TestSummaryCard extends StatelessWidget {
  const _TestSummaryCard({
    required this.results,
    required this.testing,
    required this.hasTested,
    required this.successful,
    required this.failed,
  });

  final List<_DiagnosticResult> results;
  final bool testing;
  final bool hasTested;
  final int successful;
  final int failed;

  @override
  Widget build(BuildContext context) {
    final strings = AppLocalizations.of(context);
    final colors = Theme.of(context).colorScheme;
    final overall = testing
        ? colors.primary
        : failed > 0
        ? colors.error
        : colors.tertiary;
    final headline = testing
        ? strings.networkTesting
        : failed > 0
        ? strings.networkFailed
        : strings.networkReady;
    final supporting = testing
        ? strings.networkTestHint
        : hasTested
        ? strings.networkTestSummary(successful, failed)
        : '';

    return Card(
      clipBehavior: Clip.antiAlias,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(Icons.analytics_outlined, color: colors.primary),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        strings.networkTest,
                        style: Theme.of(context).textTheme.titleMedium,
                      ),
                      if (supporting.isNotEmpty)
                        Text(
                          supporting,
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                    ],
                  ),
                ),
                Icon(
                  testing
                      ? Icons.sync_rounded
                      : failed > 0
                      ? Icons.error_outline_rounded
                      : Icons.check_circle_outline_rounded,
                  color: overall,
                ),
              ],
            ),
            const SizedBox(height: 8),
            Text(
              headline,
              style: Theme.of(context).textTheme.titleSmall
                  ?.copyWith(color: overall, fontWeight: FontWeight.w600),
            ),
            const Divider(height: 20),
            for (final result in results) _DiagnosticResultRow(result: result),
          ],
        ),
      ),
    );
  }
}

class _DiagnosticResultRow extends StatelessWidget {
  const _DiagnosticResultRow({required this.result});

  final _DiagnosticResult result;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final tint = switch (result.state) {
      _DiagnosticState.success => colors.tertiary,
      _DiagnosticState.failure => colors.error,
      _DiagnosticState.pending => colors.primary,
      _DiagnosticState.inactive => colors.onSurfaceVariant,
    };
    final stateIcon = switch (result.state) {
      _DiagnosticState.success => Icons.check_circle_rounded,
      _DiagnosticState.failure => Icons.cancel_rounded,
      _DiagnosticState.pending => Icons.more_horiz_rounded,
      _DiagnosticState.inactive => Icons.remove_circle_outline_rounded,
    };

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Row(
        children: [
          Icon(result.icon, size: 20, color: colors.onSurfaceVariant),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  result.label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                Text(
                  result.detail,
                  style: Theme.of(context).textTheme.bodySmall
                      ?.copyWith(color: tint),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          Icon(stateIcon, size: 20, color: tint),
        ],
      ),
    );
  }
}

String _safeError(Object error) => switch (error) {
  SocketException() => 'connection unavailable',
  TimeoutException() => 'timed out',
  PlatformException() => 'platform error',
  _ => 'test failed',
};
