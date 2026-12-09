import 'dart:async';
import 'dart:io';

import '../../domain/sync/hub_addresses.dart';

/// This device's IPv4 addresses with their interface names.
Future<List<InterfaceAddress>> ownInterfaceAddresses() async {
  final list = await NetworkInterface.list(type: InternetAddressType.IPv4);
  return [
    for (final i in list)
      for (final a in i.addresses) InterfaceAddress(i.name, a.address),
  ];
}

/// Searches this device's own home networks (each /24 of [sweepSubnets]) for
/// machines that accept a connection on [port], and returns them. Used when
/// none of a paired hub's stored addresses answer: the router may have given
/// the PC a new address, or both moved to another Wi-Fi. Only an open port is
/// checked here; the caller then sends its sealed request, which only the
/// real hub can open, so another machine on the port is simply skipped.
///
/// Runs at most once per [minInterval] on one network; a change of this
/// device's addresses (another Wi-Fi, a VPN on or off) allows a new search
/// at once. Plain sockets, no plugin: a TCP connect needs no multicast
/// entitlement on iOS (only the Local Network permission).
Future<List<String>> findHubOnLan(
  int port, {
  Duration connectTimeout = const Duration(milliseconds: 400),
  int parallel = 32,
  Duration minInterval = const Duration(minutes: 2),
}) async {
  final own = await ownInterfaceAddresses();
  final signature = networkSignature(own);
  final now = DateTime.now();
  final last = _lastSweep;
  if (last != null &&
      _lastSignature == signature &&
      now.difference(last) < minInterval) {
    return const [];
  }
  _lastSweep = now;
  _lastSignature = signature;

  final mine = {for (final a in own) a.address};
  final targets = [
    for (final prefix in sweepSubnets(own))
      for (var host = 1; host <= 254; host++)
        if (!mine.contains('$prefix.$host')) '$prefix.$host',
  ];
  final found = <String>[];
  for (var i = 0; i < targets.length; i += parallel) {
    final batch = targets.skip(i).take(parallel);
    final open = await Future.wait(
      batch.map((t) => _accepts(t, port, connectTimeout)),
    );
    var j = 0;
    for (final t in batch) {
      if (open[j++]) found.add(t);
    }
  }
  return found;
}

DateTime? _lastSweep;
String? _lastSignature;

Future<bool> _accepts(String host, int port, Duration timeout) async {
  try {
    final socket = await Socket.connect(host, port, timeout: timeout);
    socket.destroy();
    return true;
  } on Object {
    return false;
  }
}
