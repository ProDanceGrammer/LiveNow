import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:livenow/data/sync/http_transport.dart';
import 'package:livenow/domain/sync/sync_models.dart';
import 'package:livenow/domain/sync/unreachable.dart';

/// The words for "no address answered" and how the transport collects them.
void main() {
  setUpAll(() => HttpOverrides.global = null);

  AddressFailure f(UnreachableKind k, {int? code, String? detail}) =>
      AddressFailure('192.168.5.196', k, osCode: code, detail: detail);

  group('kindFromOsCode', () {
    test('refused, timeout and no route on every platform', () {
      for (final c in [61, 111, 10061, 1225]) {
        expect(kindFromOsCode(c), UnreachableKind.refused, reason: '$c');
      }
      for (final c in [60, 110, 10060]) {
        expect(kindFromOsCode(c), UnreachableKind.timeout, reason: '$c');
      }
      for (final c in [51, 65, 101, 113, 10051, 10065]) {
        expect(kindFromOsCode(c), UnreachableKind.noRoute, reason: '$c');
      }
      expect(kindFromOsCode(2), isNull);
      expect(kindFromOsCode(null), isNull);
    });
  });

  group('describeUnreachable', () {
    test('refused names the address and the likely cause', () {
      expect(
        describeUnreachable([
          f(UnreachableKind.refused, code: 61),
        ], isIOS: false),
        "Can't reach the hub: 192.168.5.196 — connection refused "
        "(LiveNow or the hub isn't running there)",
      );
    });

    test('timeout: different network, firewall or VPN', () {
      final t = describeUnreachable([f(UnreachableKind.timeout)], isIOS: true);
      expect(t, contains('no answer'));
      expect(t, contains('different network, firewall or VPN'));
    });

    test('no route says to allow Local Network on iOS only', () {
      final ios = describeUnreachable([
        f(UnreachableKind.noRoute, code: 65),
      ], isIOS: true);
      expect(
        ios,
        contains(
          'Allow Local Network for LiveNow in iOS Settings → Privacy & '
          'Security → Local Network',
        ),
      );
      final other = describeUnreachable([
        f(UnreachableKind.noRoute, code: 113),
      ], isIOS: false);
      expect(other, contains('no route to it'));
      expect(other, isNot(contains('iOS')));
    });

    test('DNS failure and a dropped reply', () {
      expect(
        describeUnreachable([f(UnreachableKind.dns)], isIOS: false),
        contains("the name can't be resolved"),
      );
      expect(
        describeUnreachable([f(UnreachableKind.dropped)], isIOS: false),
        contains('the reply was cut off'),
      );
    });

    test('several addresses are listed one after the other', () {
      final t = describeUnreachable(
        [
          AddressFailure('192.168.5.196', UnreachableKind.refused, osCode: 61),
          const AddressFailure('100.64.0.7', UnreachableKind.timeout),
        ],
        isIOS: false,
        target: 'the PC',
      );
      expect(t, startsWith("Can't reach the PC: 192.168.5.196 — "));
      expect(t, contains('; 100.64.0.7 — no answer'));
    });

    test('the old question is gone', () {
      final t = describeUnreachable([f(UnreachableKind.refused)], isIOS: false);
      expect(t, isNot(contains('Wi-Fi')));
      expect(t, isNot(contains('Tailscale')));
      expect(t, isNot(contains('?')));
    });

    test('an unknown error shows what the system said', () {
      expect(
        describeUnreachable([
          f(UnreachableKind.other, detail: 'Permission denied'),
        ], isIOS: false),
        endsWith('192.168.5.196 — Permission denied'),
      );
      expect(describeUnreachable(const [], isIOS: false), "Can't reach the hub.");
    });
  });

  test('the version mismatch speaks of the sync version', () {
    final text = const SyncVersionMismatch(15, 14).toString();
    expect(text, contains('sync version 15'));
    expect(text, isNot(contains('database')));
  });

  group('postFirstReachable collects why each address failed', () {
    Future<Object> failureOf(
      List<String> addresses,
      int port, {
      Duration connect = const Duration(milliseconds: 500),
    }) async {
      final client = HttpClient();
      try {
        await postFirstReachable(
          client,
          connect,
          addresses,
          port,
          '/v1/hello',
          '{}',
          headerTimeout: const Duration(milliseconds: 500),
        );
      } on Object catch (e) {
        return e;
      } finally {
        client.close(force: true);
      }
      fail('expected a failure');
    }

    test('nothing listens: refused with the error number', () async {
      final probe = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final port = probe.port;
      await probe.close();
      // Windows reports a refused loopback connect only after about a second.
      final e = await failureOf(
        ['127.0.0.1'],
        port,
        connect: const Duration(seconds: 6),
      );
      expect(e, isA<SyncUnreachable>());
      final failures = (e as SyncUnreachable).failures;
      expect(failures, hasLength(1));
      expect(failures.single.address, '127.0.0.1');
      expect(failures.single.kind, UnreachableKind.refused);
      expect(failures.single.osCode, isNotNull);
    });

    test('a reply that never starts is a timeout', () async {
      final ss = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => ss.close());
      final held = <Socket>[];
      ss.listen(held.add);
      addTearDown(() {
        for (final s in held) {
          s.destroy();
        }
      });
      final e = await failureOf(['127.0.0.1'], ss.port);
      expect((e as SyncUnreachable).failures.single.kind,
          UnreachableKind.timeout);
    });

    test('a 404 is the hub refusing this address, not "unreachable"', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((req) async {
        await req.drain<void>();
        req.response.statusCode = HttpStatus.notFound;
        await req.response.close();
      });
      final e = await failureOf(['127.0.0.1'], server.port);
      expect(e, isA<SyncAddressRefused>());
      expect(
        e.toString(),
        "The hub refused this device's address (not a home/VPN address, or "
        'blocked for 5 minutes after failed attempts)',
      );
    });
  });
}
