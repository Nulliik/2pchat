import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../l10n/app_localizations.dart';
import '../keyboard_privacy.dart';
import '../peer/native_peer_api.dart';
import '../peer/peer_invite_view.dart';
import '../peer/peer_route_labels.dart';
import '../peer/peer_routes.dart';
import '../profile/invite_links.dart';
import '../profile/peer_invite.dart';
import 'hub_search.dart';
import 'messenger_hub.dart';
import '../chat/haptics.dart';

/// A search address: a profile name and a code after the last '#'.
typedef SearchAddress = ({String name, String code});

/// Null unless [text] is name#code with the whole code of [fullSearchCode]
/// hexadecimal digits; dashes, spaces and capitals in it do not matter.
SearchAddress? parseSearchAddress(String text) {
  final value = text.trim();
  final at = value.lastIndexOf('#');
  if (at <= 0) return null;
  final name = value.substring(0, at).trim();
  final code = value
      .substring(at + 1)
      .replaceAll(RegExp(r'[\s-]'), '')
      .toLowerCase();
  if (name.isEmpty || !RegExp('^[0-9a-f]{$fullSearchCode}\$').hasMatch(code)) {
    return null;
  }
  return (name: name, code: code);
}

/// The length of a code. A shorter one, as the Kotlin client showed, could be
/// matched by a key made to match, and a tracker could try every one.
const fullSearchCode = 20;

/// This device's search address, whether it may be found, and a search for a
/// friend's address on the chosen route.
class AddressSearchCard extends StatefulWidget {
  const AddressSearchCard({
    super.key,
    required this.hub,
    required this.searches,
    required this.onFound,
    this.onInvite,
    this.initialText = '',
  });

  final MessengerHub hub;

  /// Searches of the routes that are on, tried in turn. A route that is still
  /// starting is waited for up to [routeWait].
  final List<HubBitTorrentSearch> searches;

  /// How long a search waits for a route that is starting, as Yggdrasil does
  /// for a while after the application opens.
  static const routeWait = Duration(seconds: 90);

  /// [peer] has the code and is being paired with over [route].
  final void Function(String peer, SearchAddress address, PeerRoute route)
  onFound;

  /// Takes an invitation that has no name to search by.
  final ValueChanged<PeerInvite>? onInvite;

  /// The address or invitation to begin with. The user starts the search.
  final String initialText;

  @override
  State<AddressSearchCard> createState() => _AddressSearchCardState();
}

class _AddressSearchCardState extends State<AddressSearchCard> {
  late final _address = TextEditingController(text: widget.initialText);
  bool _busy = false;
  bool _stopped = false;
  String? _error;
  HubBitTorrentSearch? _running;
  // The route being tried and whether it is still starting.
  PeerRoute? _trying;
  bool _waiting = false;

  @override
  void dispose() {
    if (_running case final search?) {
      unawaited(search.stopBitTorrentSearch().catchError((Object _) {}));
    }
    _address.dispose();
    super.dispose();
  }

  Future<void> _paste() async {
    final previous = _address.value;
    String? value;
    try {
      value = (await Clipboard.getData(Clipboard.kTextPlain))?.text?.trim();
    } on PlatformException {
      // Manual entry remains available.
    }
    if (!mounted || _busy || previous != _address.value) return;
    if (value == null || value.isEmpty || value.length > maxPeerInviteLength) {
      setState(
        () => _error = AppLocalizations.of(context).searchAddressInvalid,
      );
      return;
    }
    _address.value = TextEditingValue(
      text: value,
      selection: TextSelection.collapsed(offset: value.length),
    );
    setState(() => _error = null);
  }

  Future<void> _scan() async {
    final strings = AppLocalizations.of(context);
    final previous = _address.value;
    String? value;
    var failed = false;
    try {
      value = (await InviteLinks.instance.scan())?.trim();
    } on PlatformException {
      failed = true;
    }
    if (!mounted || _busy || previous != _address.value) return;
    if (failed) {
      setState(() => _error = strings.scanQrFailed);
      return;
    }
    if (value == null || value.isEmpty) return;
    if (parsePeerInvite(value) == null && parseSearchAddress(value) == null) {
      setState(() => _error = strings.inviteInvalid);
      return;
    }
    _address.text = value;
    await _find();
  }

  Future<void> _find() async {
    final strings = AppLocalizations.of(context);
    final text = _address.text.trim();
    final invite = parsePeerInvite(text);
    if (invite != null && invite.name == null && widget.onInvite != null) {
      setState(() => _error = null);
      widget.onInvite!(invite);
      return;
    }
    if (invite == null && text.startsWith('twopchat:')) {
      setState(() => _error = strings.inviteInvalid);
      return;
    }
    final address = switch (invite?.name) {
      final name? => (name: name, code: peerSearchCode(invite!.fingerprint)),
      null => parseSearchAddress(text),
    };
    final searches = widget.searches;
    if (address == null || searches.isEmpty) {
      setState(
        () => _error = address == null
            ? strings.searchAddressInvalid
            : strings.searchAddressRoute,
      );
      return;
    }
    setState(() {
      _busy = true;
      _stopped = false;
      _error = null;
    });
    String? failed;
    try {
      for (final search in searches) {
        _running = search;
        final route = search.activeRoute!;
        setState(() {
          _trying = route;
          _waiting = !_ready(route);
        });
        if (_waiting && !await _waitReady(route)) {
          if (!mounted || _stopped) return;
          failed ??= 'route';
          continue;
        }
        if (mounted) setState(() => _waiting = false);
        try {
          final peer = await search.findAddress(address.name, address.code);
          if (mounted && !_stopped) {
            Haptics.done();
            widget.onFound(peer, address, search.activeRoute!);
          }
          return;
        } on PeerFailure catch (failure) {
          // Another route may still find it; the first real failure tells most.
          if (failed == null || failed == 'notFound' || failed == 'route') {
            failed = failure.code;
          }
        }
        if (!mounted || _stopped) return;
      }
      setState(
        () => _error = switch (failed) {
          'notFound' => strings.searchAddressNotFound,
          'code' => strings.searchAddressInvalid,
          'peer' => strings.searchAddressInvalid,
          'trackerWait' => strings.trackerWait,
          'addressHidden' => strings.networkAddressHidden,
          'route' => strings.searchAddressRoute,
          _ => strings.trackerFailed,
        },
      );
    } finally {
      _running = null;
      _trying = null;
      _waiting = false;
      if (mounted) setState(() => _busy = false);
    }
  }

  bool _ready(PeerRoute route) => widget.hub.routeStatus(route)?.ready ?? false;

  /// Whether [route] became ready before [AddressSearchCard.routeWait], the
  /// route stopped or failed, or the search was stopped.
  Future<bool> _waitReady(PeerRoute route) async {
    final deadline = DateTime.now().add(AddressSearchCard.routeWait);
    while (mounted && !_stopped && DateTime.now().isBefore(deadline)) {
      final status = widget.hub.routeStatus(route);
      if (status == null || status.failed) return false;
      if (status.ready) return true;
      // Direct is ready at once or not at all.
      if (route == PeerRoute.direct) return false;
      await Future<void>.delayed(const Duration(milliseconds: 250));
    }
    return false;
  }

  Future<void> _stop() async {
    setState(() => _stopped = true);
    await _running?.stopBitTorrentSearch().catchError((Object _) {});
  }

  @override
  Widget build(BuildContext context) {
    final strings = AppLocalizations.of(context);
    final theme = Theme.of(context);
    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              strings.searchAddressField,
              style: theme.textTheme.titleMedium,
            ),
            const SizedBox(height: 4),
            Text(
              strings.searchAddressHint,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 16),
            Semantics(
              label: strings.searchAddressField,
              child: TextField(
                enableIMEPersonalizedLearning: !KeyboardPrivacyScope.of(context)
                    .enabled,
                key: const ValueKey('search-address'),
                controller: _address,
                enabled: !_busy,
                maxLength: maxPeerInviteLength,
                autocorrect: false,
                enableSuggestions: false,
                textInputAction: TextInputAction.search,
                decoration: InputDecoration(
                  suffixIcon: _address.text.isEmpty
                      ? IconButton(
                          key: const ValueKey('address-paste'),
                          tooltip: MaterialLocalizations.of(context)
                              .pasteButtonLabel,
                          onPressed: _busy ? null : _paste,
                          icon: const Icon(Icons.content_paste_rounded),
                        )
                      : IconButton(
                          key: const ValueKey('address-clear'),
                          tooltip: MaterialLocalizations.of(context)
                              .clearButtonTooltip,
                          onPressed: _busy
                              ? null
                              : () {
                                  _address.clear();
                                  setState(() => _error = null);
                                },
                          icon: const Icon(Icons.close_rounded),
                        ),
                  hintText:
                      MediaQuery.sizeOf(context).width < 360 ||
                          MediaQuery.textScalerOf(context).scale(16) > 19
                      ? strings.searchAddressField
                      : strings.searchAddressExample,
                  hintStyle: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                  counterText: '',
                ),
                onChanged: (_) => setState(() => _error = null),
                onSubmitted: (_) => unawaited(_find()),
              ),
            ),
            if (InviteLinks.canScan) ...[
              const SizedBox(height: 12),
              OutlinedButton.icon(
                key: const ValueKey('address-scan'),
                onPressed: _busy ? null : _scan,
                icon: const Icon(Icons.qr_code_scanner_rounded),
                label: Text(strings.scanQr),
              ),
            ],
            const SizedBox(height: 12),
            if (_busy)
              OutlinedButton.icon(
                key: const ValueKey('search-address-stop'),
                onPressed: _stopped ? null : _stop,
                icon: const Icon(Icons.stop_circle_outlined),
                label: Text(strings.stopSearch),
              )
            else
              FilledButton.icon(
                key: const ValueKey('search-address-find'),
                onPressed: _address.text.trim().isEmpty ? null : _find,
                icon: const Icon(Icons.person_search_rounded),
                label: Text(strings.searchAddressFind),
              ),
            if (_busy) ...[
              const SizedBox(height: 12),
              const LinearProgressIndicator(),
              const SizedBox(height: 4),
              Text(switch (_trying) {
                final route? when _waiting => strings.searchAddressWaiting(
                  peerRouteLabel(strings, route),
                ),
                final route? => strings.searchAddressTrying(
                  peerRouteLabel(strings, route),
                ),
                null => strings.searchAddressSearching,
              }),
            ],
            if (_error case final error?) ...[
              const SizedBox(height: 8),
              Text(error, style: TextStyle(color: theme.colorScheme.error)),
            ],
          ],
        ),
      ),
    );
  }
}

/// This device's address to give to friends, and whether they may find it.
class MyAddressCard extends StatelessWidget {
  const MyAddressCard({super.key, required this.hub});

  final MessengerHub hub;

  @override
  Widget build(BuildContext context) {
    final strings = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final own = hub.searchAddress;
    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(strings.myAddress, style: theme.textTheme.titleMedium),
            const SizedBox(height: 4),
            if (own == null)
              Text(strings.myAddressNoName)
            else ...[
              Text(
                strings.myAddressHint,
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 8),
              Container(
                decoration: BoxDecoration(
                  color: theme.colorScheme.primaryContainer.withValues(
                    alpha: .42,
                  ),
                  borderRadius: BorderRadius.circular(14),
                ),
                padding: const EdgeInsetsDirectional.fromSTEB(12, 6, 2, 6),
                child: Row(
                  children: [
                    Expanded(
                      child: SelectableText(
                        own,
                        key: const ValueKey('my-address'),
                        style: theme.textTheme.labelLarge?.copyWith(
                          color: theme.colorScheme.onPrimaryContainer,
                        ),
                      ),
                    ),
                    IconButton(
                      key: const ValueKey('my-address-copy'),
                      icon: const Icon(Icons.copy_rounded),
                      tooltip: MaterialLocalizations.of(context)
                          .copyButtonLabel,
                      onPressed: () async {
                        await Clipboard.setData(ClipboardData(text: own));
                        Haptics.select();
                        if (!context.mounted) return;
                        ScaffoldMessenger.maybeOf(context)?.showSnackBar(
                          SnackBar(content: Text(strings.myAddressCopied)),
                        );
                      },
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 8),
              SharePeerInvite(
                key: const ValueKey('my-address-invite'),
                fingerprint: hub.fingerprint,
                name: hub.ownProfile.name,
                findable: hub.discoverableNow,
              ),
            ],
            SwitchListTile(
              key: const ValueKey('discoverable'),
              contentPadding: EdgeInsets.zero,
              title: Text(strings.discoverableTitle),
              subtitle: Text(
                hub.network.discoverable && own != null && !hub.discoverableNow
                    ? '${strings.discoverableHint}\n${strings.discoverableNotNow}'
                    : strings.discoverableHint,
              ),
              value: hub.network.discoverable,
              onChanged: (on) => unawaited(hub.setDiscoverable(on)),
            ),
            if (hub.network.discoverable)
              SwitchListTile(
                key: const ValueKey('discoverable-direct'),
                contentPadding: EdgeInsets.zero,
                title: Text(strings.discoverableDirectTitle),
                subtitle: Text(strings.discoverableDirectHint),
                value: hub.network.discoverableDirect,
                onChanged: (on) => unawaited(hub.setDiscoverableDirect(on)),
              ),
          ],
        ),
      ),
    );
  }
}
