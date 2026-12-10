import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import '../../domain/ai/chat_search.dart';
import '../../domain/sync/hub_addresses.dart';
import '../../domain/sync/network_rules.dart';
import '../../domain/sync/sync_crypto.dart';
import '../../domain/sync/sync_engine.dart';
import '../../domain/sync/sync_models.dart';
import '../../domain/sync/sync_protocol.dart';
import '../../domain/sync/unreachable.dart';
import 'sync_peers.dart';

/// None of the paired device's addresses answered. [failures] says why each
/// address failed (`describeUnreachable` turns them into words); a thrower that
/// knows nothing more passes none.
class SyncUnreachable implements Exception {
  const SyncUnreachable([this.failures = const []]);
  final List<AddressFailure> failures;
  @override
  String toString() => failures.isEmpty
      ? 'The other device could not be reached.'
      : 'The other device could not be reached: ${failures.join('; ')}';
}

/// The server answered 404: it treats a source it does not accept (not a
/// private/VPN address, or banned for a while after failed attempts) like an
/// unknown path.
class SyncAddressRefused implements Exception {
  const SyncAddressRefused();
  @override
  String toString() => hubRefusedAddressMessage;
}

/// The server has no AI assistant (a plain desktop host), or refused the read.
class AiUnavailable implements Exception {
  const AiUnavailable();
  @override
  String toString() => 'The assistant is not available on that device.';
}

/// The phone side: encrypted requests to the PC's [SyncServer]. Tries the
/// stored addresses in turn and keeps the one that worked first.
class HttpTransport implements SyncTransport {
  HttpTransport({
    required this.peers,
    required this.server,
    required this.myDeviceId,
    HttpClient? client,
    this.connectTimeout = const Duration(seconds: 3),
    this.findHub,
  }) : _client = client ?? HttpClient();

  final SyncPeers peers;

  /// The paired PC (its key and addresses).
  final SyncPeer server;
  final String myDeviceId;
  final Duration connectTimeout;
  final HttpClient _client;

  /// Searches the local network for machines open on the given port, used
  /// when none of the stored addresses answer (`findHubOnLan` in the app;
  /// null = no search, e.g. in tests).
  final Future<List<String>> Function(int port)? findHub;

  /// The address the last request reached.
  String? _reached;

  void close() => _client.close(force: true);

  /// Also refreshes the stored addresses from the ones the server reports
  /// (`mergeHubAddresses`), so a PC whose address changed is still found.
  @override
  Future<SyncHello> hello() async {
    final hello = SyncHello.fromJson(await _call('/v1/hello', const {}));
    if (hello.addresses.isNotEmpty) {
      final current = await peers.get(server.deviceId);
      if (current != null) {
        final merged = mergeHubAddresses(
          reached: _reached,
          reported: hello.addresses,
          stored: current.addresses,
        );
        if (!_sameList(merged, current.addresses)) {
          await peers.setAddresses(current.deviceId, merged);
        }
      }
    }
    return hello;
  }

  static bool _sameList(List<String> a, List<String> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  @override
  Future<SyncPullPage> pull(int sinceSeq, {int limit = 500}) async =>
      SyncPullPage.fromJson(
        await _call('/v1/pull', {'since': sinceSeq, 'limit': limit}),
      );

  @override
  Future<ApplyResult> push(
    List<SyncChange> changes, {
    required bool last,
  }) async => ApplyResult.fromJson(
    await _call('/v1/push', {
      'changes': [for (final c in changes) c.toJson()],
      'last': last,
    }),
  );

  /// One authenticated, encrypted request to the server (the hub's admin
  /// routes use it; sync itself goes through hello / pull / push).
  Future<Map<String, Object?>> call(String path, Map<String, Object?> body) =>
      _call(path, body);

  /// One page of a chat thread's archive from the hub: messages older than
  /// [before] (a `created_at` cursor, null = newest), oldest first, as sync
  /// rows. Throws [AiUnavailable] when the server has no assistant.
  Future<({List<Map<String, Object?>> messages, bool more})> fetchAiHistory(
    String threadId, {
    String? before,
    int limit = 50,
  }) async {
    final r = await _call('/v1/ai/history', {
      'thread_id': threadId,
      'before': before,
      'limit': limit,
    });
    _checkAi(r);
    return (
      messages: [
        for (final m in r['messages']! as List)
          (m as Map).cast<String, Object?>(),
      ],
      more: r['more']! as bool,
    );
  }

  /// Messages of the hub's chat archive matching [query] and [range] (all
  /// chats, or [threadId]), best first, as sync rows. Throws [AiUnavailable]
  /// when the server has no assistant; an older hub answers 404 (an error).
  Future<List<Map<String, Object?>>> fetchAiSearch(
    String query, {
    String? threadId,
    ChatDateRange range = const ChatDateRange(),
    int limit = 50,
  }) async {
    final r = await _call('/v1/ai/search', {
      'query': query,
      'thread_id': threadId,
      ...range.toJson(),
      'limit': limit,
    });
    _checkAi(r);
    return [
      for (final m in r['messages']! as List) (m as Map).cast<String, Object?>(),
    ];
  }

  /// A photo original from the hub, or null when it has none by that id.
  Future<({String mime, Uint8List data})?> fetchAiBlob(String blobId) async {
    final r = await _call('/v1/ai/blob', {'blob_id': blobId});
    if (r['error'] == 'not_found') return null;
    _checkAi(r);
    return (
      mime: r['mime']! as String,
      data: base64.decode(r['data']! as String),
    );
  }

  static void _checkAi(Map<String, Object?> r) {
    if (r['error'] != null) throw const AiUnavailable();
  }

  /// Calls from this device to one peer run one after the other: each takes
  /// the next request counter from the stored one, so two at once (a sync and
  /// an admin poll of the hub) would send the same counter and the server
  /// would refuse the second as a replay.
  static final _queues = <String, Future<void>>{};

  Future<Map<String, Object?>> _call(
    String path,
    Map<String, Object?> body,
  ) async {
    final key = '$myDeviceId>${server.deviceId}';
    final previous = _queues[key] ?? Future<void>.value();
    final mine = Completer<void>();
    final tail = previous.then((_) => mine.future);
    _queues[key] = tail;
    await previous;
    try {
      return await _send(path, body);
    } finally {
      mine.complete();
      if (identical(_queues[key], tail)) _queues.remove(key);
    }
  }

  Future<Map<String, Object?>> _send(
    String path,
    Map<String, Object?> body,
  ) async {
    final current = await peers.get(server.deviceId);
    if (current == null) throw const SyncAuthException('not paired');
    // The counter is stored before the request leaves: it only ever grows.
    final counter = current.lastCounter + 1;
    await peers.setCounter(current.deviceId, counter);
    final env = await SyncEnvelope.seal(
      key: current.key,
      path: path,
      deviceId: myDeviceId,
      counter: counter,
      body: body,
    );
    final port = current.port ?? syncPort;
    final sealed = env.encode();
    Future<void> reached(String address) async {
      _reached = address;
      if (current.addresses.firstOrNull != address) {
        await peers.setAddresses(
          current.deviceId,
          [address, ...current.addresses.where((a) => a != address)]
              .take(kMaxPeerAddresses)
              .toList(),
        );
      }
    }

    String answer;
    try {
      answer = await _post(
        current.addresses,
        port,
        path,
        sealed,
        onReached: reached,
      );
    } on SyncUnreachable catch (e) {
      // The PC may have a new address (router, another Wi-Fi): look for it on
      // this network and send the SAME sealed request there. Only the real
      // hub can open it (its counter is unused), any other machine on the
      // port fails and is skipped.
      final find = findHub;
      if (find == null || !_worthSearching(e.failures)) rethrow;
      final found = [
        for (final a in await find(port))
          if (!current.addresses.contains(a)) a,
      ];
      for (final a in found) {
        try {
          final text = await _post([a], port, path, sealed);
          // Only our hub can seal a reply we can open: remember the address
          // after that, never a stranger's.
          final reply = await SyncReply.open(current.key, path, counter, text);
          await reached(a);
          return reply;
        } on Object {
          // Another machine (or another hub) on the port: try the next one;
          // if none is ours, the original reason is reported.
        }
      }
      rethrow;
    }
    return SyncReply.open(current.key, path, counter, answer);
  }

  /// A search is worth it only when nothing answered at all (timeout,
  /// nothing listening, unknown name). "No route" on iOS means the Local
  /// Network permission is off, where a search cannot help either.
  static bool _worthSearching(List<AddressFailure> failures) =>
      failures.isNotEmpty &&
      failures.every(
        (f) =>
            f.kind == UnreachableKind.timeout ||
            f.kind == UnreachableKind.refused ||
            f.kind == UnreachableKind.dns,
      );

  Future<String> _post(
    List<String> addresses,
    int port,
    String path,
    String body, {
    Future<void> Function(String address)? onReached,
  }) => postFirstReachable(
    _client,
    connectTimeout,
    addresses,
    port,
    path,
    body,
    onReached: onReached,
  );
}

/// Largest reply body accepted (a pull page with notes is far below this).
const kMaxSyncResponseBytes = 64 * 1024 * 1024;

/// The reply body must arrive within this, however slowly it trickles.
const kSyncResponseDeadline = Duration(minutes: 2);

/// POSTs [body] to the first of [addresses] that answers. The reply is read
/// with a byte cap ([maxResponseBytes]) and a total deadline
/// ([responseDeadline]); a connection that drops or stalls mid-reply counts as
/// "not reachable" (a sync step is safe to repeat), a reply over the cap is an
/// [HttpException].
Future<String> postFirstReachable(
  HttpClient client,
  Duration connectTimeout,
  List<String> addresses,
  int port,
  String path,
  String body, {
  Future<void> Function(String address)? onReached,
  int maxResponseBytes = kMaxSyncResponseBytes,
  Duration responseDeadline = kSyncResponseDeadline,
  Duration headerTimeout = const Duration(minutes: 2),
}) async {
  client.connectionTimeout = connectTimeout;
  final failures = <AddressFailure>[];
  for (final address in addresses) {
    var connecting = true;
    try {
      final req = await client.postUrl(Uri.http('$address:$port', path));
      req.headers.contentType = ContentType.json;
      req.write(body);
      final res = await req.close().timeout(headerTimeout);
      connecting = false;
      if (res.contentLength > maxResponseBytes) {
        throw const HttpException('The reply is too large.');
      }
      final text = await _readCapped(res, maxResponseBytes, responseDeadline);
      if (res.statusCode == HttpStatus.unauthorized) {
        throw const SyncAuthException(
          'The other device refused this one. Pair them again; also check '
          'that both clocks are right.',
        );
      }
      if (res.statusCode == HttpStatus.notFound) {
        throw const SyncAddressRefused();
      }
      if (res.statusCode != HttpStatus.ok) {
        throw HttpException('Sync failed (${res.statusCode})');
      }
      await onReached?.call(address);
      return text;
    } on SocketException catch (e) {
      failures.add(_socketFailure(address, e));
    } on TimeoutException {
      failures.add(AddressFailure(address, UnreachableKind.timeout));
    } on HandshakeException catch (e) {
      failures.add(
        AddressFailure(address, UnreachableKind.other, detail: e.message),
      );
    } on _ReplyDropped {
      failures.add(AddressFailure(address, UnreachableKind.dropped));
    } on HttpException catch (e) {
      // "Connection closed before full header was received": the link broke
      // before any answer. Our own refusals (status, size) come after
      // [connecting] is cleared and are real errors.
      if (!connecting) rethrow;
      failures.add(
        AddressFailure(address, UnreachableKind.dropped, detail: e.message),
      );
    }
  }
  throw SyncUnreachable(failures);
}

/// What kind of failure a [SocketException] is: by the error number first, then
/// by the system's words (a failed name lookup and a connect timeout do not
/// always carry a known number).
AddressFailure _socketFailure(String address, SocketException e) {
  final code = e.osError?.errorCode;
  final text = '${e.message} ${e.osError?.message ?? ''}'.toLowerCase();
  final kind =
      kindFromOsCode(code) ??
      (text.contains('host lookup') ||
              text.contains('nodename nor servname') ||
              text.contains('name or service not known') ||
              text.contains('no address associated')
          ? UnreachableKind.dns
          : text.contains('timed out')
          ? UnreachableKind.timeout
          : UnreachableKind.other);
  return AddressFailure(
    address,
    kind,
    osCode: code,
    detail: kind == UnreachableKind.other
        ? (e.osError?.message.isNotEmpty ?? false)
              ? e.osError!.message
              : e.message
        : null,
  );
}

class _ReplyDropped implements Exception {
  const _ReplyDropped();
}

Future<String> _readCapped(
  HttpClientResponse res,
  int max,
  Duration deadline,
) async {
  Future<List<int>> read() async {
    final bytes = BytesBuilder(copy: false);
    try {
      await for (final chunk in res) {
        bytes.add(chunk);
        if (bytes.length > max) {
          throw const HttpException('The reply is too large.');
        }
      }
    } on HttpException catch (e) {
      // "Connection closed while receiving data" etc.: the link broke.
      if (e.message.contains('too large')) rethrow;
      throw const _ReplyDropped();
    }
    return bytes.takeBytes();
  }

  final raw = await read().timeout(deadline);
  try {
    return utf8.decode(raw);
  } on FormatException {
    throw const HttpException('The reply is not text.');
  }
}

/// Pairs this device with the PC that showed [code]: proves knowledge of the
/// one-time secret, receives the long-term key and stores the PC as a peer.
Future<SyncPeer> pairWithServer({
  required PairingUri code,
  required SyncPeers peers,
  required String myDeviceId,
  required String myName,
  HttpClient? client,
  Duration connectTimeout = const Duration(seconds: 3),
}) async {
  // A code may only point at a machine on a local, VPN or hotspot network. A
  // forged QR naming a public host would make this phone wipe itself and take
  // data from a stranger's server.
  final hosts = [...code.hosts.where(isAllowedPairingHost)];
  if (hosts.isEmpty) {
    throw const FormatException(
      'This code points outside your local network, so it is refused.',
    );
  }
  final http = client ?? HttpClient();
  try {
    final key = await SyncCrypto.deriveKey(code.secret, 'livenow-pair-v1');
    final env = await SyncEnvelope.seal(
      key: key,
      path: '/v1/pair',
      deviceId: myDeviceId,
      counter: 0,
      body: {'name': myName},
    );
    final answer = await postFirstReachable(
      http,
      connectTimeout,
      hosts,
      code.port,
      '/v1/pair',
      env.encode(),
    );
    final reply = await SyncReply.open(key, '/v1/pair', 0, answer);
    // The PC that answers must be the one the code named.
    if (reply['device'] != code.deviceId) {
      throw const SyncAuthException('The PC is not the one in the code.');
    }
    final peer = SyncPeer(
      deviceId: reply['device']! as String,
      name: reply['name']! as String,
      key: base64.decode(reply['key']! as String),
      lastCounter: 0,
      addresses: hosts,
      port: code.port,
    );
    await peers.save(peer);
    return peer;
  } finally {
    if (client == null) http.close(force: true);
  }
}
