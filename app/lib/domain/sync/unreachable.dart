/// Why one address of a paired device did not answer. Pure (no dart:io), so the
/// wording is testable; `data/sync/http_transport.dart` fills it in from the
/// socket error it caught.
enum UnreachableKind {
  /// The machine answered "nothing listens on that port".
  refused,

  /// No answer at all within the time limit.
  timeout,

  /// The network said there is no route to that address (on iOS this is what
  /// a denied Local Network permission looks like).
  noRoute,

  /// The name could not be resolved.
  dns,

  /// The connection opened but the reply was cut off.
  dropped,

  /// Anything else; [AddressFailure.detail] has the system's words.
  other,
}

/// One failed attempt: [address], what [kind] of failure and the operating
/// system's error number when there was one.
class AddressFailure {
  const AddressFailure(this.address, this.kind, {this.osCode, this.detail});

  final String address;
  final UnreachableKind kind;
  final int? osCode;
  final String? detail;

  /// For the error log: nothing is hidden or translated.
  @override
  String toString() =>
      '$address ${kind.name}'
      '${osCode == null ? '' : ' (os error $osCode)'}'
      '${detail == null || detail!.isEmpty ? '' : ': $detail'}';
}

/// "Connection refused" (macOS/iOS 61, Linux/Android 111, Windows 10061 and,
/// as Dart reports it there, 1225).
const _refusedCodes = {61, 111, 10061, 1225};

/// "Timed out" (macOS/iOS 60, Linux/Android 110, Windows 10060).
const _timeoutCodes = {60, 110, 10060};

/// "No route" / "network or host unreachable" (macOS/iOS 51 and 65, Linux and
/// Android 101 and 113, Windows 10051, 10065 and 1231/1232).
const _noRouteCodes = {51, 65, 101, 113, 10051, 10065, 1231, 1232};

/// The kind an operating system error number stands for, or null when it is
/// none of the known ones.
UnreachableKind? kindFromOsCode(int? code) {
  if (code == null) return null;
  if (_refusedCodes.contains(code)) return UnreachableKind.refused;
  if (_timeoutCodes.contains(code)) return UnreachableKind.timeout;
  if (_noRouteCodes.contains(code)) return UnreachableKind.noRoute;
  return null;
}

/// One address, in words: `192.168.5.196 — connection refused (...)`.
String describeAddressFailure(AddressFailure f, {required bool isIOS}) {
  final why = switch (f.kind) {
    UnreachableKind.refused =>
      "connection refused (LiveNow or the hub isn't running there)",
    UnreachableKind.timeout =>
      'no answer (different network, firewall or VPN)',
    UnreachableKind.noRoute =>
      isIOS
          ? 'no route to it (Allow Local Network for LiveNow in iOS Settings '
                '→ Privacy & Security → Local Network)'
          : 'no route to it',
    UnreachableKind.dns => "the name can't be resolved",
    UnreachableKind.dropped => 'the reply was cut off (connection dropped)',
    UnreachableKind.other =>
      f.detail != null && f.detail!.isNotEmpty
          ? f.detail!
          : (f.osCode == null ? 'failed' : 'failed (error ${f.osCode})'),
  };
  return '${f.address} — $why';
}

/// The status text for "no address answered":
/// `Can't reach the hub: 192.168.5.196 — connection refused (...); 100.64.0.2 —
/// no answer (...)`. [target] is what was being reached ("the hub", "the PC").
String describeUnreachable(
  List<AddressFailure> failures, {
  required bool isIOS,
  String target = 'the hub',
}) {
  if (failures.isEmpty) return "Can't reach $target.";
  return "Can't reach $target: ${failures.map((f) => describeAddressFailure(f, isIOS: isIOS)).join('; ')}";
}

/// What a 404 from the sync server means: it hides its own existence from
/// addresses it does not accept (see the server's security rules).
const hubRefusedAddressMessage =
    "The hub refused this device's address (not a home/VPN address, or "
    'blocked for 5 minutes after failed attempts)';
