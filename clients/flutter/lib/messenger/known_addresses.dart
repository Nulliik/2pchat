import 'dart:io';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../l10n/app_localizations.dart';
import '../network/local_addresses.dart';
import '../peer/peer_route_labels.dart';
import '../peer/peer_routes.dart';

/// Where an address of a contact can be reached, in the order they are shown.
enum AddressKind { internet, local, yggdrasil, tor }

typedef KnownAddress = ({AddressKind kind, String endpoint});

/// The addresses among [endpoints] worth showing, by kind and best first
/// within one. The same host is shown once, whatever its port or spelling;
/// an overlay has one address, and what means something only on the contact's
/// own device is left out.
List<KnownAddress> shownAddresses(Iterable<String> endpoints) {
  final seen = <String>{};
  final found = <KnownAddress>[];
  for (final endpoint in endpoints) {
    final colon = endpoint.lastIndexOf(':');
    if (colon <= 0) continue;
    final port = int.tryParse(endpoint.substring(colon + 1));
    if (port == null || port < 1 || port > 65535) continue;
    var host = endpoint.substring(0, colon).toLowerCase();
    if (host.startsWith('[') && host.endsWith(']')) {
      host = host.substring(1, host.length - 1);
    }
    final AddressKind kind;
    if (host.endsWith('.onion')) {
      kind = AddressKind.tor;
    } else {
      final ip = _plain(InternetAddress.tryParse(host));
      final of = ip == null ? null : _kind(ip);
      if (of == null) continue;
      kind = of;
      host = ip!.address;
    }
    final overlay = kind == AddressKind.yggdrasil || kind == AddressKind.tor;
    if (!seen.add(overlay ? kind.name : host)) continue;
    found.add((
      kind: kind,
      endpoint: host.contains(':') ? '[$host]:$port' : '$host:$port',
    ));
  }
  return [
    for (final kind in AddressKind.values)
      ...found.where((address) => address.kind == kind),
  ];
}

/// An IPv4 address written as an IPv6 one is the same address. Others come
/// back in their short form.
InternetAddress? _plain(InternetAddress? ip) {
  if (ip == null) return null;
  final raw = ip.rawAddress;
  final mapped =
      raw.length == 16 &&
      raw.take(10).every((byte) => byte == 0) &&
      raw[10] == 0xff &&
      raw[11] == 0xff;
  return InternetAddress.fromRawAddress(mapped ? raw.sublist(12) : raw);
}

AddressKind? _kind(InternetAddress ip) {
  final raw = ip.rawAddress;
  if (ip.isLoopback ||
      ip.isLinkLocal ||
      ip.isMulticast ||
      raw.every((byte) => byte == 0) ||
      raw.every((byte) => byte == 255)) {
    return null;
  }
  if (ip.type == InternetAddressType.IPv6) {
    if (raw[0] & 0xfe == 0x02) return AddressKind.yggdrasil;
    return raw[0] & 0xfe == 0xfc ? AddressKind.local : AddressKind.internet;
  }
  return isInternetAddress(ip) ? AddressKind.internet : AddressKind.local;
}

/// The known addresses of a contact: the best one of each kind, and the others
/// on request.
class KnownAddresses extends StatefulWidget {
  const KnownAddresses({super.key, required this.endpoints});

  final List<String> endpoints;

  @override
  State<KnownAddresses> createState() => _KnownAddressesState();
}

class _KnownAddressesState extends State<KnownAddresses> {
  bool _all = false;

  @override
  Widget build(BuildContext context) {
    final strings = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final addresses = shownAddresses(widget.endpoints);
    if (addresses.isEmpty) return const SizedBox.shrink();
    final kinds = <AddressKind>{};
    final best = [
      for (final address in addresses)
        if (kinds.add(address.kind)) address,
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Divider(height: 16),
        Row(
          children: [
            Expanded(
              child: Text(
                strings.knownAddresses,
                style: theme.textTheme.bodyLarge?.copyWith(
                  color: colors.onSurfaceVariant,
                ),
              ),
            ),
            if (addresses.length > best.length)
              TextButton(
                key: const ValueKey('known-addresses-all'),
                onPressed: () => setState(() => _all = !_all),
                child: Text(
                  _all
                      ? strings.knownAddressesLess
                      : strings.knownAddressesAll(addresses.length),
                ),
              ),
          ],
        ),
        for (final address in _all ? addresses : best)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Row(
              children: [
                Icon(switch (address.kind) {
                  AddressKind.internet => Icons.public_rounded,
                  AddressKind.local => Icons.lan_outlined,
                  AddressKind.yggdrasil => Icons.hub_outlined,
                  AddressKind.tor => Icons.security_rounded,
                }, color: colors.onSurfaceVariant),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        switch (address.kind) {
                          AddressKind.internet => strings.peerPublicAddress,
                          AddressKind.local => strings.peerLocalNetworkAddress,
                          AddressKind.yggdrasil => peerRouteLabel(
                            strings,
                            PeerRoute.yggdrasil,
                          ),
                          AddressKind.tor => peerRouteLabel(
                            strings,
                            PeerRoute.tor,
                          ),
                        },
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: colors.onSurfaceVariant,
                        ),
                      ),
                      Text(
                        address.endpoint,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodyLarge,
                      ),
                    ],
                  ),
                ),
                IconButton(
                  tooltip: MaterialLocalizations.of(context).copyButtonLabel,
                  onPressed: () =>
                      Clipboard.setData(ClipboardData(text: address.endpoint)),
                  icon: const Icon(Icons.copy_rounded),
                ),
              ],
            ),
          ),
      ],
    );
  }
}
