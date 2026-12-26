import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../engine/engine_service.dart';
import '../l10n/app_localizations.dart';
import '../messenger/messenger_hub.dart';
import '../messenger/tor_bridge_settings.dart';
import '../peer/peer_route_labels.dart';
import '../peer/peer_routes.dart';
import '../peer/tracker_catalog.dart';
import '../stickers/sticker_sheet.dart' show askText;
import 'address_cards.dart';
import 'network_settings.dart';

/// How this device is reached, on one page: each route with its state and its
/// switch, and what it uses.
class NetworkPage extends StatelessWidget {
  const NetworkPage({super.key, required this.hub});

  final MessengerHub hub;

  static Future<void> open(BuildContext context, MessengerHub hub) =>
      Navigator.push<void>(
        context,
        MaterialPageRoute(builder: (_) => NetworkPage(hub: hub)),
      );

  @override
  Widget build(BuildContext context) {
    final strings = AppLocalizations.of(context);
    return Scaffold(
      appBar: AppBar(title: Text(strings.network)),
      body: ListenableBuilder(
        listenable: Listenable.merge([hub, hub.network, hub.traffic]),
        builder: (context, _) => _Centered(
          children: [
            ModeCard(hub: hub),
            _DirectCard(hub: hub),
            if (hub.network.mode.allows(PeerRoute.direct))
              AddressCard(hub: hub),
            ProxyCard(hub: hub),
          ],
        ),
      ),
    );
  }
}

class NetworkResetPage extends StatelessWidget {
  const NetworkResetPage({super.key, required this.hub});

  final MessengerHub hub;

  static Future<void> open(BuildContext context, MessengerHub hub) =>
      Navigator.of(context).push<void>(
        MaterialPageRoute(builder: (_) => NetworkResetPage(hub: hub)),
      );

  Future<void> _reset(BuildContext context) async {
    final strings = AppLocalizations.of(context);
    final sure = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(strings.networkReset),
        content: Text(strings.networkResetHint),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(strings.cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(strings.networkReset),
          ),
        ],
      ),
    );
    if (sure == true) await hub.resetNetwork();
  }

  @override
  Widget build(BuildContext context) {
    final strings = AppLocalizations.of(context);
    return Scaffold(
      appBar: AppBar(title: Text(strings.networkReset)),
      body: _Centered(
        children: [
          Card(
            child: ListTile(
              leading: const Icon(Icons.restart_alt_rounded),
              title: Text(strings.networkReset),
              subtitle: Text(strings.networkResetHint),
              onTap: () => _reset(context),
            ),
          ),
        ],
      ),
    );
  }
}

class _Centered extends StatelessWidget {
  const _Centered({required this.children});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) => Align(
    alignment: Alignment.topCenter,
    child: ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 660),
      child: ListView(padding: const EdgeInsets.all(16), children: children),
    ),
  );
}

class _Link extends StatelessWidget {
  const _Link({
    super.key,
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.onTap,
  });

  final IconData icon;
  final String title;
  final String subtitle;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => ListTile(
    leading: Icon(icon),
    title: Text(title),
    subtitle: Text(subtitle),
    trailing: const Icon(Icons.chevron_right_rounded),
    onTap: onTap,
  );
}

class _DirectCard extends StatelessWidget {
  const _DirectCard({required this.hub});

  final MessengerHub hub;

  @override
  Widget build(BuildContext context) {
    final strings = AppLocalizations.of(context);
    final port = hub.directPort;
    final allowed = hub.network.mode.allows(PeerRoute.direct);
    return Card(
      semanticContainer: false,
      clipBehavior: Clip.antiAlias,
      child: Column(
        children: [
          ListTile(
            title: Wrap(
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: 10,
              runSpacing: 4,
              children: [
                const Icon(Icons.lan_outlined),
                Text(peerRouteLabel(strings, PeerRoute.direct)),
                if (allowed)
                  _StateChip(
                    label: port == null
                        ? strings.networkFailed
                        : '${strings.networkPort} $port',
                    good: port != null,
                  ),
              ],
            ),
            subtitle: Text(
              allowed ? strings.networkDirectHint : strings.networkModeOff,
            ),
          ),
          SwitchListTile(
            key: const ValueKey('network-mapping'),
            secondary: MediaQuery.sizeOf(context).width < 380
                ? null
                : const Icon(Icons.router_outlined),
            title: Text(strings.networkMapping),
            subtitle: Text(switch (hub.portMapping) {
              _ when !hub.network.portMapping => strings.networkMappingHint,
              _ when hub.hidesAddress || hub.network.proxy.isNotEmpty =>
                strings.networkMappingPaused,
              PortMappingState.off ||
              PortMappingState.searching => strings.networkMappingSearch,
              PortMappingState.open => strings.networkMappingOpen,
              PortMappingState.failed => strings.networkMappingFailed,
              PortMappingState.private => strings.networkMappingPrivate,
            }),
            value: hub.network.portMapping,
            onChanged: allowed
                ? (on) => unawaited(hub.setPortMapping(on))
                : null,
          ),
        ],
      ),
    );
  }
}

class _VpnSwitch extends StatefulWidget {
  const _VpnSwitch({required this.hub});

  final MessengerHub hub;

  @override
  State<_VpnSwitch> createState() => _VpnSwitchState();
}

class _VpnSwitchState extends State<_VpnSwitch> {
  bool _busy = false;

  Future<void> _set(bool on) async {
    final strings = AppLocalizations.of(context);
    final messenger = ScaffoldMessenger.of(context);
    setState(() => _busy = true);
    String? problem;
    try {
      if (!await widget.hub.setVpn(on)) problem = strings.networkVpnDenied;
    } catch (_) {
      problem = strings.peerRouteError;
    }
    if (mounted) setState(() => _busy = false);
    if (problem != null) {
      messenger.showSnackBar(SnackBar(content: Text(problem)));
    }
  }

  @override
  Widget build(BuildContext context) {
    final strings = AppLocalizations.of(context);
    final hub = widget.hub;
    final denied =
        hub.network.vpn &&
        !hub.vpnRunning &&
        (hub.routeStatus(PeerRoute.yggdrasil)?.ready ?? false);
    return SwitchListTile(
      key: const ValueKey('network-vpn'),
      secondary: MediaQuery.sizeOf(context).width < 380
          ? null
          : const Icon(Icons.vpn_lock_rounded),
      title: Text(strings.networkVpn),
      subtitle: Text(
        denied ? strings.networkVpnDenied : strings.networkVpnHint,
      ),
      value: hub.network.vpn,
      onChanged: _busy ? null : _set,
    );
  }
}

class _StateChip extends StatelessWidget {
  const _StateChip({
    required this.label,
    required this.good,
    this.busy = false,
  });

  final String label;
  final bool good;
  final bool busy;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: good
            ? colors.primaryContainer
            : busy
            ? colors.surfaceContainerHighest
            : colors.errorContainer,
        borderRadius: BorderRadius.circular(20),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
        child: Text(label, style: Theme.of(context).textTheme.labelMedium),
      ),
    );
  }
}

class YggdrasilSettingsPage extends StatelessWidget {
  const YggdrasilSettingsPage({
    super.key,
    required this.hub,
    this.networkHints = true,
  });

  final MessengerHub hub;
  final bool networkHints;

  static Future<void> open(
    BuildContext context,
    MessengerHub hub, {
    bool networkHints = true,
  }) => Navigator.of(context).push<void>(
    MaterialPageRoute(
      builder: (_) =>
          YggdrasilSettingsPage(hub: hub, networkHints: networkHints),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final strings = AppLocalizations.of(context);
    return Scaffold(
      appBar: AppBar(title: Text(peerRouteLabel(strings, PeerRoute.yggdrasil))),
      body: ListenableBuilder(
        listenable: Listenable.merge([hub, hub.network]),
        builder: (context, _) => _Centered(
          children: [
            _RouteCard(
              hub: hub,
              route: PeerRoute.yggdrasil,
              networkHints: networkHints,
              hint: strings.networkMeshHint,
              icon: Icons.hub_outlined,
              children: [
                if (Platform.isAndroid) _VpnSwitch(hub: hub),
                _Link(
                  key: const ValueKey('network-peers'),
                  icon: Icons.device_hub_rounded,
                  title: strings.networkPeers,
                  subtitle: strings.networkPeersUsed(
                    hub.network.meshPeers.length,
                  ),
                  onTap: () => Navigator.push<void>(
                    context,
                    MaterialPageRoute(builder: (_) => MeshPeersPage(hub: hub)),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class TorSettingsPage extends StatelessWidget {
  const TorSettingsPage({
    super.key,
    required this.hub,
    this.networkHints = true,
  });

  final MessengerHub hub;
  final bool networkHints;

  static Future<void> open(
    BuildContext context,
    MessengerHub hub, {
    bool networkHints = true,
  }) => Navigator.of(context).push<void>(
    MaterialPageRoute(
      builder: (_) => TorSettingsPage(hub: hub, networkHints: networkHints),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final strings = AppLocalizations.of(context);
    final torStatus = hub.routeStatus(PeerRoute.tor);
    return Scaffold(
      appBar: AppBar(title: Text(peerRouteLabel(strings, PeerRoute.tor))),
      body: ListenableBuilder(
        listenable: Listenable.merge([hub, hub.network]),
        builder: (context, _) => _Centered(
          children: [
            _RouteCard(
              hub: hub,
              route: PeerRoute.tor,
              networkHints: networkHints,
              hint: strings.networkTorHint,
              icon: Icons.security_rounded,
              children: [
                if (networkHints && torStatus != null && !torStatus.ready)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
                    child: Text(strings.torBridgesStuck),
                  ),
              ],
            ),
            _Heading(strings.torBridgesTitle),
            TorBridgeChooser(hub: hub),
          ],
        ),
      ),
    );
  }
}

class _RouteCard extends StatefulWidget {
  const _RouteCard({
    required this.hub,
    required this.route,
    required this.networkHints,
    required this.hint,
    required this.icon,
    required this.children,
  });

  final MessengerHub hub;
  final PeerRoute route;
  final bool networkHints;
  final String hint;
  final IconData icon;
  final List<Widget> children;

  @override
  State<_RouteCard> createState() => _RouteCardState();
}

class _RouteCardState extends State<_RouteCard> {
  bool _busy = false;

  Future<void> _run(Future<void> Function() action) async {
    final strings = AppLocalizations.of(context);
    final messenger = ScaffoldMessenger.of(context);
    setState(() => _busy = true);
    try {
      await action();
    } catch (_) {
      if (widget.networkHints) {
        messenger.showSnackBar(
          SnackBar(
            content: Text(
              widget.route == PeerRoute.tor
                  ? strings.networkTorTroubleshoot
                  : widget.route == PeerRoute.yggdrasil
                  ? strings.networkMeshTroubleshoot
                  : strings.networkDirectTroubleshoot,
            ),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _renew() async {
    final strings = AppLocalizations.of(context);
    final sure = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(strings.renewAddressTitle),
        content: Text(strings.renewAddressHint),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(strings.cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(strings.renewAddress),
          ),
        ],
      ),
    );
    if (sure == true) await _run(() => widget.hub.renewAddress(widget.route));
  }

  @override
  Widget build(BuildContext context) {
    final strings = AppLocalizations.of(context);
    final route = widget.route;
    final hub = widget.hub;
    final status = hub.routeStatus(route);
    final endpoint = status?.ready == true ? status!.endpoint : null;
    final allowed = hub.network.mode.allows(route);
    final issue = status == null
        ? null
        : torBootstrapLabel(strings, status.bootstrapIssue);
    return Card(
      semanticContainer: false,
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SwitchListTile(
            key: ValueKey('network-${route.name}'),
            secondary: MediaQuery.sizeOf(context).width < 380
                ? null
                : Icon(widget.icon),
            value: status != null,
            title: Text(peerRouteLabel(strings, route)),
            subtitle: Text(allowed ? widget.hint : strings.networkModeOff),
            onChanged: _busy || !allowed
                ? null
                : (on) => _run(
                    () => on ? hub.startRoute(route) : hub.stopRoute(route),
                  ),
          ),
          if (status != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: Row(
                children: [
                  _StateChip(
                    label: status.ready && status.links == 0
                        ? strings.networkNoLinks
                        : status.ready
                        ? strings.networkReady
                        : status.failed
                        ? strings.networkFailed
                        : '${strings.peerStarting} ${status.progress ?? 0}%',
                    good: status.ready && status.links != 0,
                    busy: !status.failed,
                  ),
                  if (issue != null) ...[
                    const SizedBox(width: 8),
                    Expanded(child: Text(issue)),
                  ],
                ],
              ),
            ),
          if (widget.networkHints && status?.failed == true)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
              child: Text(
                route == PeerRoute.tor
                    ? strings.networkTorTroubleshoot
                    : route == PeerRoute.yggdrasil
                    ? strings.networkMeshTroubleshoot
                    : strings.networkDirectTroubleshoot,
              ),
            ),
          if (status != null && !status.ready && !status.failed)
            LinearProgressIndicator(
              value: status.progress == null ? null : status.progress! / 100,
            ),
          if (endpoint != null)
            ListTile(
              dense: true,
              title: Text(strings.peerLocalAddress),
              subtitle: Text(endpoint),
              trailing: IconButton(
                tooltip: MaterialLocalizations.of(context).copyButtonLabel,
                onPressed: () =>
                    Clipboard.setData(ClipboardData(text: endpoint)),
                icon: const Icon(Icons.copy_rounded),
              ),
            ),
          ...widget.children,
          if (status != null)
            Align(
              alignment: AlignmentDirectional.centerEnd,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(8, 0, 8, 8),
                child: TextButton.icon(
                  onPressed: _busy ? null : _renew,
                  icon: const Icon(Icons.autorenew_rounded),
                  label: Text(strings.renewAddress),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// Yggdrasil nodes: the user's own and public ones.
class MeshPeersPage extends StatefulWidget {
  const MeshPeersPage({super.key, required this.hub});

  final MessengerHub hub;

  @override
  State<MeshPeersPage> createState() => _MeshPeersPageState();
}

class _MeshPeersPageState extends State<MeshPeersPage> {
  NetworkSettings get _settings => widget.hub.network;
  bool _applying = false;

  Future<void> _add() async {
    final strings = AppLocalizations.of(context);
    final messenger = ScaffoldMessenger.of(context);
    final text = await askText(
      context,
      title: strings.networkPeerAdd,
      label: 'tls://example.org:443',
      max: 320,
    );
    if (text != null && !await _settings.addPeer(text)) {
      messenger.showSnackBar(
        SnackBar(content: Text(strings.networkPeerInvalid)),
      );
    }
  }

  Future<void> _apply() async {
    final strings = AppLocalizations.of(context);
    final messenger = ScaffoldMessenger.of(context);
    setState(() => _applying = true);
    try {
      await widget.hub.applyMeshPeers();
    } catch (_) {
      messenger.showSnackBar(SnackBar(content: Text(strings.peerRouteError)));
    } finally {
      if (mounted) setState(() => _applying = false);
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([widget.hub, _settings]),
    builder: (context, _) {
      final strings = AppLocalizations.of(context);
      final custom = _settings.customPeers;
      final used = _settings.meshPeers.toSet();
      return Scaffold(
        appBar: AppBar(
          title: Text(strings.networkPeers),
          actions: [
            if (_settings.checking)
              const Padding(
                padding: EdgeInsets.all(14),
                child: SizedBox.square(
                  dimension: 20,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
              )
            else
              TextButton.icon(
                key: const ValueKey('peers-check'),
                onPressed: _settings.mode.allows(PeerRoute.yggdrasil)
                    ? () => unawaited(_settings.checkPeers())
                    : null,
                icon: const Icon(Icons.speed_rounded),
                label: Text(strings.networkCheck),
              ),
          ],
        ),
        bottomNavigationBar: SafeArea(
          minimum: const EdgeInsets.fromLTRB(16, 8, 16, 12),
          child: Center(
            heightFactor: 1,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 628),
              child: SizedBox(
                width: double.infinity,
                child: FilledButton.icon(
                  key: const ValueKey('peers-add'),
                  onPressed: _add,
                  icon: const Icon(Icons.add_rounded),
                  label: Text(strings.networkPeerAdd),
                ),
              ),
            ),
          ),
        ),
        body: _Centered(
          children: [
            if (widget.hub.meshPeersChanged)
              Card(
                semanticContainer: false,
                color: Theme.of(context).colorScheme.secondaryContainer,
                child: ListTile(
                  title: Text(strings.networkApplyHint),
                  trailing: FilledButton(
                    key: const ValueKey('peers-apply'),
                    onPressed: _applying ? null : _apply,
                    child: Text(strings.networkApply),
                  ),
                ),
              ),
            Padding(
              padding: const EdgeInsets.all(8),
              child: Text(strings.networkPeersHint),
            ),
            if (custom.isNotEmpty) ...[
              _Heading(strings.networkPeersOwn),
              Card(
                semanticContainer: false,
                child: Column(
                  children: [
                    for (final peer in custom.keys)
                      _peer(peer, used, removable: true),
                  ],
                ),
              ),
            ],
            _Heading(strings.networkPeersPublic),
            Card(
              semanticContainer: false,
              child: Column(
                children: [
                  SwitchListTile(
                    key: const ValueKey('peers-public'),
                    value: _settings.usesPublicPeers,
                    title: Text(strings.networkPeersPublicUse),
                    subtitle: Text(strings.networkPeersPublicHint),
                    onChanged: _settings.setPublicPeers,
                  ),
                  if (_settings.usesPublicPeers)
                    for (final peer in _settings.publicPeers)
                      if (!custom.containsKey(peer)) _peer(peer, used),
                ],
              ),
            ),
          ],
        ),
      );
    },
  );

  Widget _peer(String peer, Set<String> used, {bool removable = false}) {
    final strings = AppLocalizations.of(context);
    final uri = parseMeshPeer(peer)!;
    final delay = _settings.delay(peer);
    final tile = CheckboxListTile(
      dense: true,
      value: _settings.peerEnabled(peer),
      controlAffinity: ListTileControlAffinity.leading,
      title: Text('${uri.host}:${uri.port}'),
      subtitle: Text(
        [
          uri.scheme.toUpperCase(),
          if (used.contains(peer)) strings.networkPeerUsed,
        ].join(' · '),
      ),
      secondary: _settings.checked(peer)
          ? _StateChip(
              label: delay == null
                  ? strings.networkNoAnswer
                  : strings.networkDelay(delay),
              good: delay != null && delay < 300,
              busy: delay != null,
            )
          : null,
      onChanged: (value) =>
          unawaited(_settings.setPeerEnabled(peer, value ?? false)),
    );
    return removable
        ? _Removable(onRemove: () => _settings.removePeer(peer), child: tile)
        : tile;
  }
}

/// The button stands beside the row: inside, readers of the screen would take
/// both for one.
class _Removable extends StatelessWidget {
  const _Removable({required this.onRemove, required this.child});

  final VoidCallback onRemove;
  final Widget child;

  @override
  Widget build(BuildContext context) => Row(
    children: [
      Expanded(child: child),
      IconButton(
        tooltip: AppLocalizations.of(context).networkRemove,
        onPressed: onRemove,
        icon: const Icon(Icons.delete_outline_rounded),
      ),
      const SizedBox(width: 4),
    ],
  );
}

class _Heading extends StatelessWidget {
  const _Heading(this.text);

  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(8, 16, 8, 4),
    child: Text(
      text,
      style: Theme.of(context).textTheme.titleSmall
          ?.copyWith(color: Theme.of(context).colorScheme.primary),
    ),
  );
}

/// Trackers that a search asks, and the DHT.
class TrackersPage extends StatelessWidget {
  const TrackersPage({super.key, required this.settings});

  final NetworkSettings settings;

  static Future<void> open(BuildContext context, NetworkSettings settings) =>
      Navigator.of(context).push<void>(
        MaterialPageRoute(builder: (_) => TrackersPage(settings: settings)),
      );

  Future<void> _add(BuildContext context) async {
    final strings = AppLocalizations.of(context);
    final messenger = ScaffoldMessenger.of(context);
    final text = await askText(
      context,
      title: strings.networkTrackerAdd,
      label: 'https://example.org/announce',
      max: 512,
    );
    if (text != null && !await settings.addTracker(text)) {
      messenger.showSnackBar(
        SnackBar(content: Text(strings.networkTrackerInvalid)),
      );
    }
  }

  Future<void> _bootstrap(BuildContext context) async {
    final strings = AppLocalizations.of(context);
    final text = await askText(
      context,
      title: strings.dhtBootstrap,
      label: strings.dhtBootstrap,
      initial: settings.dhtBootstrap,
      max: 64,
    );
    if (text != null) await settings.setDhtBootstrap(text);
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: settings,
    builder: (context, _) {
      final strings = AppLocalizations.of(context);
      final custom = settings.customTrackers;
      return Scaffold(
        appBar: AppBar(title: Text(strings.networkTrackers)),
        bottomNavigationBar: SafeArea(
          minimum: const EdgeInsets.fromLTRB(16, 8, 16, 12),
          child: Center(
            heightFactor: 1,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 628),
              child: SizedBox(
                width: double.infinity,
                child: FilledButton.icon(
                  key: const ValueKey('trackers-add'),
                  onPressed: () => _add(context),
                  icon: const Icon(Icons.add_rounded),
                  label: Text(strings.networkTrackerAdd),
                ),
              ),
            ),
          ),
        ),
        body: _Centered(
          children: [
            Padding(
              padding: const EdgeInsets.all(8),
              child: Text(strings.networkTrackersHint),
            ),
            if (custom.isNotEmpty) ...[
              _Heading(strings.networkTrackersOwn),
              Card(
                semanticContainer: false,
                child: Column(
                  children: [
                    for (final url in custom.keys)
                      _tracker(strings, url, removable: true),
                  ],
                ),
              ),
            ],
            for (final (title, route) in [
              (strings.networkTrackersInternet, PeerRoute.direct),
              (strings.networkTrackersMesh, PeerRoute.yggdrasil),
            ]) ...[
              _Heading('$title · ${settings.trackers(route).length}'),
              Card(
                semanticContainer: false,
                child: Column(
                  children: [
                    for (final url in trackerCatalog[route]!)
                      if (!custom.containsKey(url)) _tracker(strings, url),
                  ],
                ),
              ),
            ],
            const _Heading('Mainline DHT'),
            Card(
              semanticContainer: false,
              child: Column(
                children: [
                  SwitchListTile(
                    key: const ValueKey('trackers-dht'),
                    value: settings.dhtWanted,
                    title: const Text('Mainline DHT'),
                    subtitle: Text(
                      settings.proxy.isEmpty
                          ? strings.networkDhtHint
                          : strings.networkTrackerProxied,
                    ),
                    onChanged: settings.proxy.isEmpty ? settings.setDht : null,
                  ),
                  if (settings.dhtWanted)
                    ListTile(
                      title: Text(strings.dhtBootstrap),
                      subtitle: Text(
                        settings.dhtBootstrap.isEmpty
                            ? strings.networkNotSet
                            : settings.dhtBootstrap,
                      ),
                      trailing: const Icon(Icons.edit_rounded),
                      onTap: () => _bootstrap(context),
                    ),
                ],
              ),
            ),
          ],
        ),
      );
    },
  );

  Widget _tracker(
    AppLocalizations strings,
    String url, {
    bool removable = false,
  }) {
    final uri = Uri.parse(url);
    final tile = SwitchListTile(
      dense: true,
      value: settings.trackerEnabled(url),
      title: Text(uri.host),
      subtitle: Text(
        '${uri.scheme.toUpperCase()}${uri.hasPort ? ' · ${uri.port}' : ''}'
        '${settings.trackerUsable(url) ? '' : ' · ${strings.networkTrackerProxied}'}',
      ),
      onChanged: (value) => unawaited(settings.setTrackerEnabled(url, value)),
    );
    return removable
        ? _Removable(onRemove: () => settings.removeTracker(url), child: tile)
        : tile;
  }
}
