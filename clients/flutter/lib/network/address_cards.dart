import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../l10n/app_localizations.dart';
import '../messenger/messenger_hub.dart';
import '../stickers/sticker_sheet.dart' show askText;
import 'network_settings.dart';
import 'socks.dart';

/// The user's own SOCKS5 proxy.
class ProxyCard extends StatefulWidget {
  const ProxyCard({super.key, required this.hub});

  final MessengerHub hub;

  @override
  State<ProxyCard> createState() => _ProxyCardState();
}

class _ProxyCardState extends State<ProxyCard> {
  bool _busy = false;

  NetworkSettings get _settings => widget.hub.network;

  Future<void> _run(Future<void> Function() action) async {
    final strings = AppLocalizations.of(context);
    final messenger = ScaffoldMessenger.of(context);
    setState(() => _busy = true);
    try {
      await action();
    } catch (_) {
      messenger.showSnackBar(SnackBar(content: Text(strings.peerRouteError)));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _edit({required bool on}) async {
    final strings = AppLocalizations.of(context);
    final messenger = ScaffoldMessenger.of(context);
    final text = await askText(
      context,
      title: strings.networkProxyAddress,
      label: '127.0.0.1:1080',
      initial: _settings.proxyAddress,
      max: 260,
    );
    if (text == null) return;
    await _run(() async {
      if (!await widget.hub.setProxy(text, on: on)) {
        messenger.showSnackBar(
          SnackBar(content: Text(strings.networkProxyInvalid)),
        );
      }
    });
  }

  Future<void> _check() async {
    final strings = AppLocalizations.of(context);
    final messenger = ScaffoldMessenger.of(context);
    setState(() => _busy = true);
    var works = true;
    try {
      await askProxy(_settings.proxyAddress);
    } catch (_) {
      works = false;
    }
    if (mounted) setState(() => _busy = false);
    messenger.showSnackBar(
      SnackBar(
        content: Text(
          works ? strings.networkProxyWorks : strings.networkProxySilent,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final strings = AppLocalizations.of(context);
    final address = _settings.proxyAddress;
    return Card(
      semanticContainer: false,
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SwitchListTile(
            key: const ValueKey('network-proxy'),
            secondary: const Icon(Icons.alt_route_rounded),
            title: Text(strings.networkProxy),
            subtitle: Text(strings.networkProxyHint),
            value: _settings.proxyOn,
            onChanged: _busy
                ? null
                : (on) => on && address.isEmpty
                      ? unawaited(_edit(on: true))
                      : unawaited(
                          _run(() => widget.hub.setProxy(address, on: on)),
                        ),
          ),
          if (address.isNotEmpty)
            Padding(
              padding: const EdgeInsetsDirectional.only(end: 8),
              child: Row(
                children: [
                  Expanded(
                    child: ListTile(
                      key: const ValueKey('network-proxy-address'),
                      dense: true,
                      title: Text(strings.networkProxyAddress),
                      subtitle: Text(address),
                      trailing: const Icon(Icons.edit_rounded),
                      onTap: _busy ? null : () => _edit(on: _settings.proxyOn),
                    ),
                  ),
                  TextButton(
                    key: const ValueKey('network-proxy-check'),
                    onPressed: _busy ? null : _check,
                    child: Text(strings.networkProxyCheck),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

/// Which routes are used at all.
class ModeCard extends StatefulWidget {
  const ModeCard({super.key, required this.hub});

  final MessengerHub hub;

  @override
  State<ModeCard> createState() => _ModeCardState();
}

class _ModeCardState extends State<ModeCard> {
  bool _busy = false;

  Future<void> _set(NetworkMode mode) async {
    final messenger = ScaffoldMessenger.of(context);
    final strings = AppLocalizations.of(context);
    setState(() => _busy = true);
    try {
      await widget.hub.setNetworkMode(mode);
    } catch (_) {
      messenger.showSnackBar(SnackBar(content: Text(strings.peerRouteError)));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final strings = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final mode = widget.hub.network.mode;
    final running = mode.routes.any(
      (route) => widget.hub.routeStatus(route) != null,
    );
    return Card(
      semanticContainer: false,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          spacing: 12,
          children: [
            Row(
              children: [
                const Icon(Icons.alt_route_rounded),
                const SizedBox(width: 16),
                Expanded(
                  child: Text(
                    strings.networkMode,
                    style: theme.textTheme.bodyLarge,
                  ),
                ),
              ],
            ),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final (value, label) in [
                  (NetworkMode.any, strings.networkModeAny),
                  (NetworkMode.overlays, strings.networkModeOverlays),
                  (NetworkMode.mesh, strings.networkModeMesh),
                  (NetworkMode.tor, strings.networkModeTor),
                ])
                  ChoiceChip(
                    key: ValueKey('network-mode-${value.name}'),
                    label: Text(label),
                    selected: mode == value,
                    onSelected: _busy
                        ? null
                        : (_) {
                            if (mode != value) unawaited(_set(value));
                          },
                  ),
              ],
            ),
            Text(
              switch (mode) {
                NetworkMode.any => strings.networkModeAnyHint,
                NetworkMode.overlays => strings.networkModeOverlaysHint,
                NetworkMode.mesh => strings.networkModeMeshHint,
                NetworkMode.tor => strings.networkModeTorHint,
              },
              style: theme.textTheme.bodySmall,
            ),
            if (!running)
              Text(
                strings.networkModeIdle,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.error,
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// When the own internet address is told.
class AddressCard extends StatelessWidget {
  const AddressCard({super.key, required this.hub});

  final MessengerHub hub;

  @override
  Widget build(BuildContext context) {
    final strings = AppLocalizations.of(context);
    final policy = hub.network.addressPolicy;
    return Card(
      semanticContainer: false,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          spacing: 12,
          children: [
            Row(
              children: [
                Icon(
                  hub.hidesAddress
                      ? Icons.visibility_off_outlined
                      : Icons.visibility_outlined,
                ),
                const SizedBox(width: 16),
                Expanded(
                  child: Text(
                    strings.networkAddress,
                    style: Theme.of(context).textTheme.bodyLarge,
                  ),
                ),
              ],
            ),
            SegmentedButton<AddressPolicy>(
              key: const ValueKey('network-address'),
              showSelectedIcon: false,
              segments: [
                for (final (value, label) in [
                  (AddressPolicy.always, strings.networkAddressAlways),
                  (AddressPolicy.auto, strings.networkAddressAuto),
                  (AddressPolicy.never, strings.networkAddressNever),
                ])
                  ButtonSegment(value: value, label: Text(label)),
              ],
              selected: {policy},
              onSelectionChanged: (chosen) =>
                  unawaited(hub.setAddressPolicy(chosen.single)),
            ),
            Text(
              switch (policy) {
                AddressPolicy.always => strings.networkAddressAlwaysHint,
                AddressPolicy.auto => strings.networkAddressAutoHint,
                AddressPolicy.never => strings.networkAddressNeverHint,
              },
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ],
        ),
      ),
    );
  }
}
