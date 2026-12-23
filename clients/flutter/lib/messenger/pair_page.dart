import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../engine/engine_service.dart' show EngineFailure, PeerPresence;
import '../l10n/app_localizations.dart';
import '../keyboard_privacy.dart';
import '../network/local_addresses.dart';
import '../network/network_page.dart';
import '../peer/bittorrent_search_panel.dart';
import '../peer/lan_discovery.dart';
import '../peer/peer_invite_view.dart';
import '../peer/peer_route_labels.dart';
import '../peer/peer_routes.dart';
import '../profile/invite_links.dart';
import '../profile/peer_invite.dart';
import 'address_search.dart';
import 'background_mode.dart';
import 'hub_search.dart';
import 'messenger_hub.dart';
import 'tor_bridge_settings.dart';

/// Adds a contact over the chosen route: verify the fingerprint, connect,
/// save. Pops with the new contact's fingerprint.
class PairPage extends StatefulWidget {
  const PairPage({
    super.key,
    required this.hub,
    this.onBack,
    this.onContactAdded,
    this.embedded = false,
    this.invite,
  });

  final MessengerHub hub;
  final VoidCallback? onBack;
  final ValueChanged<String>? onContactAdded;
  final bool embedded;

  /// The invitation link that opened this page.
  final OpenedInvite? invite;

  @override
  State<PairPage> createState() => _PairPageState();
}

class _PairPageState extends State<PairPage> {
  final _peer = TextEditingController();
  final _endpoint = TextEditingController();
  PeerRoute _route = PeerRoute.direct;
  late final _bitTorrent = {
    for (final route in [PeerRoute.direct, PeerRoute.yggdrasil])
      route: HubBitTorrentSearch(widget.hub, route),
  };
  List<String> _addresses = const [];
  LanDiscovery? _scan;
  List<NearbyPeer> _nearby = const [];
  String? _pending;
  // The name advertised by a search address or received profile.
  String? _found;
  PeerRoute? _foundRoute;
  bool _busy = false;
  bool _advancedOptions = false;
  String? _addressSnapshot;
  String? _error;
  late final AppLifecycleListener _lifecycle;

  @override
  void initState() {
    super.initState();
    widget.hub.addListener(_watch);
    // Android announces presence on the LAN only while the window is visible.
    _lifecycle = AppLifecycleListener(
      onStateChange: (state) {
        if (state != AppLifecycleState.resumed &&
            BackgroundMode.supported &&
            _scan != null) {
          unawaited(_toggleNearby());
        }
      },
    );
    unawaited(_loadAddresses());
  }

  @override
  void didUpdateWidget(PairPage old) {
    super.didUpdateWidget(old);
    // The invitation shows in the search card, which the other view leaves out.
    if (widget.invite != null && !identical(widget.invite, old.invite)) {
      _advancedOptions = false;
      _error = null;
    }
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    widget.hub.removeListener(_watch);
    if (_scan != null) unawaited(BackgroundMode.setMulticast(false));
    _scan?.close();
    _peer.dispose();
    _endpoint.dispose();
    super.dispose();
  }

  Future<void> _loadAddresses() async {
    final list = <String>[];
    final port = widget.hub.directPort;
    if (port == null ||
        widget.hub.hidesAddress ||
        !widget.hub.network.mode.allows(PeerRoute.direct) ||
        widget.hub.network.proxy.isNotEmpty) {
      if (mounted) setState(() => _addresses = const []);
      return;
    }
    final endpoint = widget.hub.publicDirectAddress;
    if (endpoint.isNotEmpty) list.add(endpoint);
    try {
      for (final address in await localAddresses()) {
        list.add(joinAddress(address, port));
      }
    } catch (_) {
      // A mapped public address may still be available.
    }
    if (mounted) setState(() => _addresses = list.toSet().toList());
  }

  void _watch() {
    final addressState =
        '${widget.hub.directPort}|${widget.hub.publicDirectAddress}|${widget.hub.portMapping}|${widget.hub.hidesAddress}|${widget.hub.network.mode}|${widget.hub.network.proxy}';
    if (_addressSnapshot != addressState) {
      _addressSnapshot = addressState;
      unawaited(_loadAddresses());
    }
    // The route may be left out meanwhile.
    if (_scan != null && widget.hub.directPort == null) {
      unawaited(_toggleNearby());
    }
    final peer = _pending;
    if (peer == null || !mounted) return;
    if (widget.hub.engine.peer(peer)?.presence == PeerPresence.online) {
      _pending = null;
      unawaited(_save(peer));
    }
  }

  Future<void> _save(String peer) async {
    final strings = AppLocalizations.of(context);
    final advertisedName = widget.hub.shownProfile(peer).name.trim();
    final name = advertisedName.isNotEmpty
        ? advertisedName
        : (_found?.trim().isNotEmpty ?? false)
        ? _found!.trim()
        : '${peer.substring(0, 12)}…';
    if (!mounted) return;
    final found = _found != null;
    final route = _foundRoute ?? _route;
    _found = _foundRoute = null;
    try {
      await widget.hub.saveContact(peer, name, route: route);
      if (!mounted) return;
      if (found) {
        ScaffoldMessenger.maybeOf(context)
            ?.showSnackBar(SnackBar(content: Text(strings.searchAddressSent)));
      }
      final callback = widget.onContactAdded;
      if (callback != null) {
        callback(peer);
      } else {
        Navigator.of(context).pop(peer);
      }
    } catch (_) {
      if (mounted) setState(() => _error = strings.contactsError);
    }
  }

  /// Verifies the pasted fingerprint or invitation and either dials the given
  /// address or waits for the friend to dial in.
  Future<void> _verify({required bool dial}) async {
    final strings = AppLocalizations.of(context);
    final invite = parsePeerInvite(_peer.text.trim());
    if (invite == null) {
      setState(() => _error = strings.peerFingerprintError);
      return;
    }
    if (!await confirmPeerFingerprint(context, invite) || !mounted) return;
    if (invite.address case final address?) {
      // The invitation names its route; the user starts it before dialing.
      _endpoint.text = address.endpoint;
      final ready = widget.hub.routeStatus(address.route)?.ready ?? false;
      setState(() {
        _route = address.route;
        if (!ready) {
          _error = strings.inviteRouteMismatch;
          _advancedOptions = true;
        }
      });
      if (!ready) return;
    }
    final endpoint = _endpoint.text.trim();
    setState(() {
      _busy = true;
      _error = null;
      _pending = invite.fingerprint;
    });
    try {
      if (dial) {
        await widget.hub.pair(_route, invite.fingerprint, endpoint);
      } else {
        await widget.hub.engine.allowPairing(invite.fingerprint);
      }
      _watch();
    } on EngineFailure {
      if (mounted) {
        setState(() {
          _pending = null;
          _error = strings.peerConnectError;
        });
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// An invitation without a name: it is dialed at its address, if it has one.
  void _useInvite(PeerInvite invite) {
    if (invite.address == null) {
      setState(
        () => _error = AppLocalizations.of(context).inviteOnlyFingerprint,
      );
      return;
    }
    _peer.text = peerInviteLink(invite.fingerprint, address: invite.address);
    unawaited(_verify(dial: true));
  }

  Future<void> _toggleNearby() async {
    final port = widget.hub.directPort;
    if (_scan != null) {
      _scan!.close();
      setState(() {
        _scan = null;
        _nearby = const [];
      });
      await BackgroundMode.setMulticast(false);
      return;
    }
    if (port == null) return;
    try {
      await BackgroundMode.setMulticast(true);
      final scan = await LanDiscovery.start(
        port: port,
        onChange: (peers) {
          if (mounted) setState(() => _nearby = peers);
        },
        onStopped: (failed) {
          unawaited(BackgroundMode.setMulticast(false));
          if (!mounted) return;
          setState(() {
            _scan = null;
            _nearby = const [];
            if (failed) _error = AppLocalizations.of(context).nearbyError;
          });
        },
      );
      if (!mounted) {
        scan.close();
        return;
      }
      setState(() => _scan = scan);
    } catch (_) {
      await BackgroundMode.setMulticast(false);
      if (mounted) {
        setState(() => _error = AppLocalizations.of(context).nearbyError);
      }
    }
  }

  Future<void> _startRoute() async {
    setState(() => _error = null);
    try {
      await widget.hub.startRoute(_route);
    } catch (_) {
      if (mounted) {
        setState(() => _error = AppLocalizations.of(context).peerRouteError);
      }
    }
  }

  Future<void> _renewAddress() async {
    final strings = AppLocalizations.of(context);
    final confirmed = await showDialog<bool>(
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
    if (confirmed != true || !mounted) return;
    await _changeRoute(() => widget.hub.renewAddress(_route));
  }

  Future<void> _changeRoute(Future<void> Function() change) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await change();
    } catch (_) {
      if (mounted) {
        setState(() => _error = AppLocalizations.of(context).peerRouteError);
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// Route choice, and for Yggdrasil or Tor the controls to start it.
  List<Widget> _routeControls(AppLocalizations strings) {
    final status = widget.hub.routeStatus(_route);
    return [
      Text(
        strings.pairRouteTitle,
        style: Theme.of(context).textTheme.titleSmall,
      ),
      const SizedBox(height: 4),
      SegmentedButton<PeerRoute>(
        segments: [
          for (final route in PeerRoute.values)
            ButtonSegment(
              value: route,
              label: Text(peerRouteLabel(strings, route)),
            ),
        ],
        selected: {_route},
        onSelectionChanged: _busy
            ? null
            : (choice) => setState(() {
                _route = choice.single;
                _error = null;
              }),
      ),
      const SizedBox(height: 12),
      if (!widget.hub.network.mode.allows(_route))
        Text(strings.networkModeOff)
      else if (_route != PeerRoute.direct && status == null) ...[
        if (_route == PeerRoute.yggdrasil)
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.device_hub_rounded),
            title: Text(strings.networkPeers),
            subtitle: Text(
              strings.networkPeersUsed(widget.hub.network.meshPeers.length),
            ),
            trailing: const Icon(Icons.chevron_right_rounded),
            onTap: () => Navigator.push<void>(
              context,
              MaterialPageRoute(builder: (_) => MeshPeersPage(hub: widget.hub)),
            ),
          ),
        if (_route == PeerRoute.tor) TorBridgeChooser(hub: widget.hub),
        const SizedBox(height: 8),
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: FilledButton.tonal(
            onPressed: _startRoute,
            child: Text(strings.peerStart),
          ),
        ),
      ],
      if (_route != PeerRoute.direct && status != null && !status.ready) ...[
        Text(
          status.failed
              ? strings.peerRouteError
              : '${strings.peerStarting} ${status.progress ?? 0}%',
        ),
        if (_route == PeerRoute.tor)
          if (torBootstrapLabel(strings, status.bootstrapIssue)
              case final detail?)
            Text(detail),
        if (_route == PeerRoute.tor) ...[
          Text(strings.torBridgesStuck),
          const SizedBox(height: 8),
          TorBridgeChooser(hub: widget.hub),
        ],
      ],
      if (_route != PeerRoute.direct && status != null)
        Wrap(
          spacing: 8,
          children: [
            TextButton(
              key: const ValueKey('route-stop'),
              onPressed: _busy
                  ? null
                  : () => _changeRoute(() => widget.hub.stopRoute(_route)),
              child: Text(strings.peerStop),
            ),
            TextButton(
              key: const ValueKey('route-renew'),
              onPressed: _busy ? null : _renewAddress,
              child: Text(strings.renewAddress),
            ),
          ],
        ),
    ];
  }

  /// An invitation or fingerprint, the friend's address, and the buttons that
  /// check it and connect or wait.
  Widget _connectFields(AppLocalizations strings, bool routeReady) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      TextField(
        enableIMEPersonalizedLearning: !KeyboardPrivacyScope.of(context)
            .enabled,
        key: const ValueKey('pair-peer'),
        controller: _peer,
        readOnly: _busy,
        autocorrect: false,
        enableSuggestions: false,
        maxLength: maxPeerInviteLength,
        decoration: InputDecoration(
          labelText: strings.fingerprintOrInvite,
          counterText: '',
          prefixIcon: const Icon(Icons.link_rounded),
        ),
      ),
      const SizedBox(height: 8),
      TextField(
        enableIMEPersonalizedLearning: !KeyboardPrivacyScope.of(context)
            .enabled,
        key: const ValueKey('pair-endpoint'),
        controller: _endpoint,
        readOnly: _busy,
        autocorrect: false,
        enableSuggestions: false,
        decoration: InputDecoration(
          labelText: strings.peerRemoteAddress,
          prefixIcon: const Icon(Icons.lan_outlined),
        ),
      ),
      const SizedBox(height: 12),
      ListenableBuilder(
        listenable: Listenable.merge([_endpoint, _peer]),
        builder: (_, _) => Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            FilledButton.icon(
              key: const ValueKey('pair-connect'),
              // An invitation can bring its own address and route.
              onPressed:
                  _busy ||
                      parsePeerInvite(_peer.text)?.address == null &&
                          (!routeReady || _endpoint.text.trim().isEmpty)
                  ? null
                  : () => _verify(dial: true),
              icon: const Icon(Icons.verified_user_outlined),
              label: Text(strings.pairConnect),
            ),
            const SizedBox(height: 4),
            TextButton(
              key: const ValueKey('pair-wait'),
              onPressed: _busy || !routeReady
                  ? null
                  : () => _verify(dial: false),
              child: Text(strings.pairAccept),
            ),
          ],
        ),
      ),
    ],
  );

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([widget.hub, widget.hub.network]),
    builder: (context, _) => _build(context),
  );

  Widget _build(BuildContext context) {
    final strings = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final fingerprint = widget.hub.fingerprint;
    final status = widget.hub.routeStatus(_route);
    final overlayEndpoint = _route == PeerRoute.direct || status?.ready != true
        ? null
        : status?.endpoint;
    final inviteAddress = overlayEndpoint == null
        ? null
        : PeerInviteAddress.parse(_route, overlayEndpoint);
    final routeReady = _route == PeerRoute.direct
        ? widget.hub.directPort != null
        : status?.ready == true;
    final ownName = widget.hub.ownProfile.name.trim();
    final ownAbout = widget.hub.ownProfile.about.trim();
    return Scaffold(
      appBar: AppBar(
        automaticallyImplyLeading: false,
        leading: widget.embedded ? null : BackButton(onPressed: widget.onBack),
        title: Text(
          MediaQuery.sizeOf(context).width < 360
              ? strings.findFriend
              : strings.pairTitle,
        ),
        actions: [
          IconButton(
            key: const ValueKey('pair-advanced'),
            tooltip: _advancedOptions
                ? strings.pairHideAdvanced
                : strings.pairShowAdvanced,
            onPressed: () =>
                setState(() => _advancedOptions = !_advancedOptions),
            icon: Icon(
              _advancedOptions ? Icons.tune_rounded : Icons.tune_outlined,
            ),
          ),
          IconButton(
            key: const ValueKey('pair-network'),
            tooltip: strings.network,
            onPressed: () => NetworkPage.open(context, widget.hub),
            icon: const Icon(Icons.settings_outlined),
          ),
        ],
      ),
      body: Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: BoxConstraints(maxWidth: widget.embedded ? 820 : 660),
          child: ListView(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
            keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
            children: [
              if (!_advancedOptions) ...[
                AddressSearchCard(
                  key: ObjectKey(widget.invite),
                  hub: widget.hub,
                  initialText: widget.invite?.link ?? '',
                  onInvite: _useInvite,
                  searches: [
                    // Also those still starting: the search waits for them.
                    for (final route in _bitTorrent.keys)
                      if (widget.hub.network.mode.allows(route) &&
                          !(widget.hub.routeStatus(route)?.failed ?? true))
                        _bitTorrent[route]!,
                  ],
                  onFound: (peer, address, route) {
                    setState(() {
                      _found = address.name;
                      _foundRoute = route;
                      _pending = peer;
                    });
                    _watch();
                  },
                ),
                const SizedBox(height: 12),
                MyAddressCard(hub: widget.hub),
                const SizedBox(height: 24),
                Text(strings.pairOtherWays, style: theme.textTheme.titleSmall),
                const SizedBox(height: 8),
                Card(
                  margin: EdgeInsets.zero,
                  clipBehavior: Clip.antiAlias,
                  child: Column(
                    children: [
                      ExpansionTile(
                        key: const ValueKey('pair-invite'),
                        leading: const Icon(Icons.qr_code_rounded),
                        title: Text(strings.pairInviteTitle),
                        subtitle: Text(strings.pairInviteHint),
                        childrenPadding: const EdgeInsets.fromLTRB(
                          16,
                          0,
                          16,
                          16,
                        ),
                        children: [
                          Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              CircleAvatar(
                                radius: 30,
                                backgroundImage:
                                    widget.hub.ownProfile.avatar == null
                                    ? null
                                    : MemoryImage(
                                        widget.hub.ownProfile.avatar!,
                                      ),
                                child: widget.hub.ownProfile.avatar == null
                                    ? Text(
                                        ownName.isEmpty
                                            ? '2P'
                                            : ownName.characters.first
                                                  .toUpperCase(),
                                      )
                                    : null,
                              ),
                              const SizedBox(width: 16),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      ownName.isEmpty ? '2PChat' : ownName,
                                      style: theme.textTheme.titleMedium,
                                    ),
                                    if (ownAbout.isNotEmpty) ...[
                                      const SizedBox(height: 2),
                                      Text(ownAbout),
                                    ],
                                    const SizedBox(height: 6),
                                    _CopyLine(
                                      label: strings.peerLocalFingerprint,
                                      value: fingerprint,
                                    ),
                                    if (_route == PeerRoute.direct &&
                                        routeReady)
                                      if (_addresses.isNotEmpty) ...[
                                        const SizedBox(height: 4),
                                        for (final address in _addresses)
                                          _CopyLine(
                                            label:
                                                address ==
                                                    widget
                                                        .hub
                                                        .publicDirectAddress
                                                ? strings.peerPublicAddress
                                                : strings
                                                      .peerLocalNetworkAddress,
                                            value: address,
                                          ),
                                        Padding(
                                          padding: const EdgeInsets.symmetric(
                                            vertical: 4,
                                          ),
                                          child: Text(
                                            strings.peerDirectAddressHint,
                                            style: theme.textTheme.bodySmall,
                                          ),
                                        ),
                                      ] else
                                        Padding(
                                          padding: const EdgeInsets.only(
                                            top: 8,
                                          ),
                                          child: Text(
                                            strings.peerAddressUnavailable,
                                          ),
                                        ),
                                    if (_route != PeerRoute.direct &&
                                        inviteAddress != null)
                                      _CopyLine(
                                        label: strings.peerLocalAddress,
                                        value: inviteAddress.endpoint,
                                      ),
                                    SharePeerInvite(
                                      fingerprint: fingerprint,
                                      name: ownName,
                                      findable: widget.hub.discoverableNow,
                                      address: inviteAddress,
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          ),
                        ],
                      ),
                      const Divider(height: 1),
                      ExpansionTile(
                        key: const ValueKey('pair-manual'),
                        leading: const Icon(Icons.lan_outlined),
                        title: Text(strings.pairManualTitle),
                        subtitle: Text(strings.pairManualHint),
                        childrenPadding: const EdgeInsets.fromLTRB(
                          16,
                          0,
                          16,
                          16,
                        ),
                        expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          if (_route == PeerRoute.direct) ...[
                            Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                Text(
                                  strings.nearbyDevices,
                                  style: theme.textTheme.titleMedium,
                                ),
                                const SizedBox(height: 4),
                                Text(
                                  _scan == null
                                      ? strings.nearbyHint
                                      : strings.nearbySearching,
                                ),
                                for (final peer in _nearby)
                                  ListTile(
                                    contentPadding: EdgeInsets.zero,
                                    leading: const Icon(Icons.devices_rounded),
                                    title: Text(peer.code),
                                    subtitle: Text(peer.endpoint),
                                    onTap: () => _endpoint.text = peer.endpoint,
                                  ),
                                OutlinedButton.icon(
                                  onPressed: widget.hub.directPort == null
                                      ? null
                                      : _toggleNearby,
                                  icon: Icon(
                                    _scan == null
                                        ? Icons.radar_rounded
                                        : Icons.stop_circle_outlined,
                                  ),
                                  label: Text(
                                    _scan == null
                                        ? strings.startSearch
                                        : strings.stopSearch,
                                  ),
                                ),
                              ],
                            ),
                            const Divider(height: 32),
                          ],
                          Text(strings.pairConnectHint),
                          const SizedBox(height: 12),
                          _connectFields(strings, routeReady),
                        ],
                      ),
                    ],
                  ),
                ),
              ],
              if (_advancedOptions) ...[
                Text(strings.pairHint),
                const SizedBox(height: 12),
                ..._routeControls(strings),
              ],
              if (_advancedOptions) const SizedBox(height: 12),
              if (_advancedOptions &&
                  _route == PeerRoute.direct &&
                  routeReady &&
                  _addresses.isNotEmpty)
                _SectionCard(
                  title: strings.myAddresses,
                  child: Column(
                    children: [
                      for (final address in _addresses)
                        _CopyLine(label: strings.peerDirect, value: address),
                    ],
                  ),
                ),
              if (_advancedOptions)
                if (_bitTorrent[_route] case final search? when routeReady) ...[
                  const SizedBox(height: 12),
                  BitTorrentSearchPanel(
                    key: ValueKey(_route),
                    model: search,
                    settings: widget.hub.network,
                    onChoose: (endpoint) => _endpoint.text = endpoint,
                  ),
                ],
              if (_advancedOptions)
                _SectionCard(
                  title: strings.pairConnectTitle,
                  hint: strings.pairConnectHint,
                  child: _connectFields(strings, routeReady),
                ),
              if (_pending != null) ...[
                const SizedBox(height: 12),
                Row(
                  children: [
                    const SizedBox.square(
                      dimension: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    ),
                    const SizedBox(width: 12),
                    Expanded(child: Text(strings.pairWaiting)),
                  ],
                ),
              ],
              if (_error case final error?) ...[
                const SizedBox(height: 12),
                Text(error, style: TextStyle(color: theme.colorScheme.error)),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _SectionCard extends StatelessWidget {
  const _SectionCard({required this.title, this.hint, required this.child});

  final String title;
  final String? hint;
  final Widget child;

  @override
  Widget build(BuildContext context) => Card(
    margin: EdgeInsets.zero,
    child: Padding(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(title, style: Theme.of(context).textTheme.titleMedium),
          if (hint case final text?) ...[
            const SizedBox(height: 4),
            Text(text, style: Theme.of(context).textTheme.bodyMedium),
          ],
          const SizedBox(height: 12),
          child,
        ],
      ),
    ),
  );
}

class _NameDialog extends StatefulWidget {
  const _NameDialog({required this.strings});

  final AppLocalizations strings;

  @override
  State<_NameDialog> createState() => _NameDialogState();
}

class _NameDialogState extends State<_NameDialog> {
  late final _name = TextEditingController();

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final strings = widget.strings;
    return AlertDialog(
      title: Text(strings.saveContact),
      content: TextField(
        enableIMEPersonalizedLearning: !KeyboardPrivacyScope.of(context)
            .enabled,
        key: const ValueKey('contact-name'),
        controller: _name,
        autofocus: true,
        maxLength: 48,
        decoration: InputDecoration(labelText: strings.contactName),
        onSubmitted: (value) {
          final name = value.trim();
          Navigator.pop(context, name.isEmpty ? null : name);
        },
      ),
      actions: [
        FilledButton(
          onPressed: () {
            final name = _name.text.trim();
            Navigator.pop(context, name.isEmpty ? null : name);
          },
          child: Text(strings.saveContact),
        ),
      ],
    );
  }
}

class _CopyLine extends StatelessWidget {
  const _CopyLine({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) => ListTile(
    contentPadding: EdgeInsets.zero,
    title: Text(label),
    subtitle: SelectableText(value),
    trailing: IconButton(
      icon: const Icon(Icons.copy_rounded),
      tooltip: MaterialLocalizations.of(context).copyButtonLabel,
      onPressed: () => Clipboard.setData(ClipboardData(text: value)),
    ),
  );
}
