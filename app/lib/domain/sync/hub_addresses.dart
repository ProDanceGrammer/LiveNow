/// Which addresses a hub offers its phones, how a phone updates its stored
/// list from them, and which of the phone's own networks it may search for a
/// lost hub. Pure (no dart:io): the callers pass interface names and
/// addresses in.
library;

/// One IPv4 address of a network interface, as `NetworkInterface.list` gives
/// it.
class InterfaceAddress {
  const InterfaceAddress(this.interfaceName, this.address);

  final String interfaceName;
  final String address;
}

/// At most this many addresses are kept for a paired device.
const kMaxPeerAddresses = 8;

/// Adapters a phone can never reach: Hyper-V / WSL switches and desktop
/// virtual machines.
final _virtualAdapter = RegExp(
  r'vEthernet|WSL|Hyper-V|VirtualBox|VMware|Loopback',
  caseSensitive: false,
);

/// VPN tunnels: usable only from inside that VPN, so they go last.
final _vpnAdapter = RegExp(
  r'VPN|TAP|TUN|WireGuard|Proton|Nord|Mullvad|OpenVPN|utun|ipsec|ppp',
  caseSensitive: false,
);

/// The home network's adapters: tried first.
final _lanAdapter = RegExp(
  r'^(Wi-?Fi|WLAN|Wireless|Ethernet|LAN|en\d|eth\d|wlan\d)',
  caseSensitive: false,
);

final _ipv4 = RegExp(r'^(\d{1,3})\.(\d{1,3})\.(\d{1,3})\.(\d{1,3})$');

List<int>? _octets(String address) {
  final m = _ipv4.firstMatch(address);
  if (m == null) return null;
  final parts = [for (var i = 1; i <= 4; i++) int.parse(m.group(i)!)];
  return parts.any((p) => p > 255) ? null : parts;
}

/// True for an IPv4 literal (a name such as `pc.local` is not one).
bool isIpv4Literal(String address) => _octets(address) != null;

bool _isLinkLocalOrLoopback(List<int> o) =>
    o[0] == 127 || (o[0] == 169 && o[1] == 254);

/// 10/8, 172.16/12, 192.168/16: the ranges a home or office network uses.
bool _isLanRange(List<int> o) =>
    o[0] == 10 ||
    (o[0] == 172 && o[1] >= 16 && o[1] <= 31) ||
    (o[0] == 192 && o[1] == 168);

/// The hub's addresses for its phones, best first: home-network adapters
/// (Wi-Fi / Ethernet), then other adapters, then VPN tunnels and 100.x
/// (Tailscale / carrier) addresses; virtual-machine switches are left out.
/// Ends with `<host>.local`, which Windows 10+, macOS and iOS resolve over
/// mDNS, so a phone still finds the PC after the router hands it a new address.
List<String> rankHubAddresses(
  List<InterfaceAddress> interfaces,
  String hostName,
) {
  int rank(InterfaceAddress a) {
    if (a.address.startsWith('100.')) return 3;
    if (_vpnAdapter.hasMatch(a.interfaceName)) return 2;
    if (_lanAdapter.hasMatch(a.interfaceName)) return 0;
    return 1;
  }

  final usable = <InterfaceAddress>[];
  for (final a in interfaces) {
    final o = _octets(a.address);
    if (o == null || _isLinkLocalOrLoopback(o)) continue;
    if (_virtualAdapter.hasMatch(a.interfaceName)) continue;
    usable.add(a);
  }
  // A stable sort: equal ranks keep the system's order.
  final indexed = [for (var i = 0; i < usable.length; i++) (i, usable[i])];
  indexed.sort((x, y) {
    final r = rank(x.$2).compareTo(rank(y.$2));
    return r != 0 ? r : x.$1.compareTo(y.$1);
  });
  final out = <String>[];
  for (final (_, a) in indexed) {
    if (!out.contains(a.address)) out.add(a.address);
  }
  final host = hostName.trim();
  if (host.isNotEmpty) {
    out.add(host.toLowerCase().endsWith('.local') ? host : '$host.local');
  }
  return out;
}

/// The phone's new address list for its hub after a hello that reported
/// [reported]: the address that just worked ([reached]) first, then what the
/// hub reported, then the stored NAMES (a hand-typed host name is kept). A
/// stored IP address the hub no longer reports is dropped: IP addresses are
/// the hub's to report, so an old one only costs a timeout. Capped at
/// [kMaxPeerAddresses].
List<String> mergeHubAddresses({
  required String? reached,
  required List<String> reported,
  required List<String> stored,
}) {
  final out = <String>[];
  void add(String a) {
    final t = a.trim();
    if (t.isNotEmpty && !out.contains(t)) out.add(t);
  }

  if (reached != null) add(reached);
  reported.forEach(add);
  for (final a in stored) {
    if (!isIpv4Literal(a)) add(a);
  }
  return out.length > kMaxPeerAddresses
      ? out.sublist(0, kMaxPeerAddresses)
      : out;
}

/// Mobile data, tunnels and virtual switches: never searched.
final _noSweepAdapter = RegExp(
  r'^(pdp_ip|rmnet|ccmni|utun|ipsec|tun|ppp|bridge|awdl|llw)|'
  r'vEthernet|WSL|Hyper-V|VirtualBox|VMware|VPN|TAP|WireGuard|Proton',
  caseSensitive: false,
);

/// The /24 prefixes (`192.168.5`) of this device's own home-network
/// addresses, where a lost hub is searched for. Mobile data, VPN tunnels,
/// virtual switches and 100.x are skipped: a hub is never there, or the
/// network is far too large to search.
List<String> sweepSubnets(List<InterfaceAddress> interfaces) {
  final out = <String>[];
  for (final a in interfaces) {
    final o = _octets(a.address);
    if (o == null || !_isLanRange(o)) continue;
    if (_noSweepAdapter.hasMatch(a.interfaceName)) continue;
    final prefix = '${o[0]}.${o[1]}.${o[2]}';
    if (!out.contains(prefix)) out.add(prefix);
  }
  return out;
}

/// A fingerprint of this device's addresses: it changes when the device moves
/// to another network (or a VPN goes on or off).
String networkSignature(List<InterfaceAddress> interfaces) {
  final all = [
    for (final a in interfaces) '${a.interfaceName}=${a.address}',
  ]..sort();
  return all.join(',');
}
