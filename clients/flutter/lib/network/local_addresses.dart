import 'dart:io';

/// Networks of virtual machines and tunnels: nobody else is in them.
final _virtual = RegExp(
  r'vethernet|virtualbox|vmware|vmnet|hyper-v|\bwsl\b|docker|^br-|^veth|^virbr'
  r'|^tun\d|^tap\d|^utun|^wg\d|^ppp\d|wireguard|openvpn|wintun|tap-windows'
  r'|yggdrasil',
  caseSensitive: false,
);

/// Mobile networks share their IPv4 addresses.
final _mobile = RegExp(r'^rmnet|^ccmni|^pdp_ip', caseSensitive: false);

/// Whether others may reach this device at [address] of the interface [name].
bool isReachable(String name, InternetAddress address) {
  if (_virtual.hasMatch(name) ||
      address.isLoopback ||
      address.isLinkLocal ||
      address.isMulticast) {
    return false;
  }
  return address.type == InternetAddressType.IPv4
      ? !_mobile.hasMatch(name)
      // Global ones; Yggdrasil's are told with its own route.
      : address.rawAddress.first & 0xe0 == 0x20;
}

/// The addresses where others may reach this device, IPv4 first.
Future<List<String>> localAddresses() async {
  final v4 = <String>[];
  final v6 = <String>[];
  for (final nic in await NetworkInterface.list()) {
    for (final address in nic.addresses) {
      if (!isReachable(nic.name, address)) continue;
      (address.type == InternetAddressType.IPv4 ? v4 : v6).add(address.address);
    }
  }
  return {...v4.take(6), ...v6.take(2)}.toList();
}

/// `192.0.2.1:5`, `[2001:db8::1]:5`.
String joinAddress(String address, int port) =>
    address.contains(':') ? '[$address]:$port' : '$address:$port';
