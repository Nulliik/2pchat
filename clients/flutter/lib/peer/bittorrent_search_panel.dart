import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../l10n/app_localizations.dart';
import '../keyboard_privacy.dart';
import 'native_peer_api.dart';
import 'peer_routes.dart';
import '../network/network_page.dart';
import '../network/network_settings.dart';

enum _Source { trackers, dht }

/// What the panel needs from its owner: the previous per-screen controller
/// or the application engine. Failures are reported as [PeerFailure].
typedef BitTorrentResults = ({
  List<String> peers,
  int responded,
  int? total,
  int? announced,
});

abstract interface class BitTorrentSearch {
  PeerRoute? get activeRoute;
  bool get busy;
  Future<BitTorrentResults> findTrackers(
    List<String> trackers,
    String name,
    String code,
  );
  Future<BitTorrentResults> findDht(String bootstrap, String name, String code);
  Future<void> stopBitTorrentSearch();
}

class BitTorrentSearchPanel extends StatefulWidget {
  const BitTorrentSearchPanel({
    super.key,
    required this.model,
    required this.settings,
    required this.onChoose,
  });

  final BitTorrentSearch model;
  final NetworkSettings settings;
  final ValueChanged<String> onChoose;

  @override
  State<BitTorrentSearchPanel> createState() => _BitTorrentSearchPanelState();
}

class _BitTorrentSearchPanelState extends State<BitTorrentSearchPanel> {
  final _name = TextEditingController();
  final _code = TextEditingController();
  BitTorrentResults? _results;
  String? _error;
  bool _busy = false;
  bool _stopping = false;
  bool _expanded = false;
  _Source _source = _Source.trackers;

  @override
  void dispose() {
    if (_busy) {
      unawaited(widget.model.stopBitTorrentSearch().catchError((Object _) {}));
    }
    _name.dispose();
    _code.dispose();
    super.dispose();
  }

  Future<void> _search() async {
    setState(() {
      _busy = true;
      _error = null;
      _results = null;
    });
    try {
      final model = widget.model;
      final name = _name.text;
      final code = _code.text;
      final result = await switch (_source) {
        _Source.trackers => model.findTrackers(
          widget.settings.trackers(model.activeRoute ?? PeerRoute.direct),
          name,
          code,
        ),
        _Source.dht => model.findDht(
          widget.settings.dhtBootstrap,
          name,
          code,
        ),
      };
      if (mounted && !_stopping) setState(() => _results = result);
    } on PeerFailure catch (error) {
      if (mounted && !_stopping) setState(() => _error = error.code);
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _stopping = false;
        });
      }
    }
  }

  void _chooseSource(_Source source) {
    if (_source == source) return;
    setState(() {
      _source = source;
      _results = null;
      _error = null;
    });
  }

  Future<void> _stop() async {
    setState(() => _stopping = true);
    try {
      await widget.model.stopBitTorrentSearch();
    } on PeerFailure {
      // The room can close while a stop command is in flight.
    }
  }

  @override
  Widget build(BuildContext context) {
    final strings = AppLocalizations.of(context);
    final results = _results;
    final dht = _source == _Source.dht && widget.settings.dht;
    final responseSummary = switch (results) {
      (responded: final count, total: final total?, peers: _, announced: _) =>
        strings.trackerResponses(count, total),
      (
        responded: final count,
        announced: final announced?,
        peers: _,
        total: _,
      ) =>
        strings.dhtResponses(count, announced),
      _ => null,
    };
    final detail = switch ((_busy, _error, results?.peers.isEmpty)) {
      (true, _, _) => dht ? strings.dhtSearching : strings.trackerSearching,
      (_, 'trackerWait', _) => strings.trackerWait,
      (_, 'dhtWait', _) => strings.dhtWait,
      (_, 'addressHidden', _) => strings.networkAddressHidden,
      (_, String(), _) => dht ? strings.dhtFailed : strings.trackerFailed,
      (_, _, true) => dht ? strings.dhtEmpty : strings.trackerEmpty,
      _ => null,
    };
    return Card(
      semanticContainer: false,
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            OutlinedButton.icon(
              onPressed: _busy
                  ? null
                  : () => setState(() => _expanded = !_expanded),
              icon: Icon(_expanded ? Icons.expand_less : Icons.expand_more),
              label: Text(strings.trackerDiscovery),
            ),
            if (_expanded) ...[
              const SizedBox(height: 12),
              Text(dht ? strings.dhtHint : strings.trackerHint),
              const SizedBox(height: 12),
              if (widget.model.activeRoute == PeerRoute.direct &&
                  widget.settings.dht)
                Wrap(
                  spacing: 8,
                  children: [
                    ChoiceChip(
                      label: Text(strings.networkTrackers),
                      selected: !dht,
                      onSelected: _busy
                          ? null
                          : (_) => _chooseSource(_Source.trackers),
                    ),
                    ChoiceChip(
                      label: const Text('Mainline DHT'),
                      selected: dht,
                      onSelected: _busy
                          ? null
                          : (_) => _chooseSource(_Source.dht),
                    ),
                  ],
                ),
              ListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(
                  dht
                      ? widget.settings.dhtBootstrap.isEmpty
                            ? strings.networkNotSet
                            : widget.settings.dhtBootstrap
                      : strings.networkTrackersUsed(
                          widget.settings
                              .trackers(
                                widget.model.activeRoute ?? PeerRoute.direct,
                              )
                              .length,
                        ),
                ),
                trailing: const Icon(Icons.tune_rounded),
                onTap: () => Navigator.push<void>(
                  context,
                  MaterialPageRoute(
                    builder: (_) => TrackersPage(settings: widget.settings),
                  ),
                ),
              ),
              const SizedBox(height: 8),
              _field(context, _name, strings.trackerName, 64),
              const SizedBox(height: 8),
              _field(context, _code, strings.trackerCode, 64, secret: true),
              const SizedBox(height: 8),
              OutlinedButton(
                onPressed: _stopping || widget.model.busy
                    ? null
                    : _busy
                    ? _stop
                    : _search,
                child: Text(
                  _busy
                      ? strings.stopSearch
                      : dht
                      ? strings.dhtFind
                      : strings.trackerFind,
                ),
              ),
              if (detail != null)
                Semantics(
                  container: true,
                  liveRegion: true,
                  child: Text(detail),
                ),
              if (responseSummary != null)
                Semantics(
                  container: true,
                  liveRegion: true,
                  child: Text(responseSummary),
                ),
              for (final endpoint in results?.peers ?? const <String>[])
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(endpoint),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () => widget.onChoose(endpoint),
                ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _field(
    BuildContext context,
    TextEditingController controller,
    String label,
    int limit, {
    bool secret = false,
  }) => TextField(
    enableIMEPersonalizedLearning: !KeyboardPrivacyScope.of(context).enabled,
    controller: controller,
    readOnly: _busy,
    autocorrect: false,
    enableSuggestions: false,
    obscureText: secret,
    maxLength: limit,
    decoration: InputDecoration(labelText: label, counterText: ''),
  );
}
