import 'package:flutter_test/flutter_test.dart';
import 'package:livenow/domain/sync/hub_addresses.dart';
import 'package:livenow/domain/sync/sync_models.dart';

void main() {
  group('rankHubAddresses', () {
    test('a Windows PC with a VPN and WSL: Wi-Fi first, WSL left out, '
        'the VPN last, then the .local name', () {
      // As `NetworkInterface.list` reports them on such a PC.
      final out = rankHubAddresses(const [
        InterfaceAddress('ProtonVPN', '10.2.0.2'),
        InterfaceAddress('Wi-Fi', '192.168.5.190'),
        InterfaceAddress('vEthernet (WSL (Hyper-V firewall))', '172.28.48.1'),
      ], 'DESKTOP-LSAEK2H');
      expect(out, ['192.168.5.190', '10.2.0.2', 'DESKTOP-LSAEK2H.local']);
    });

    test('Ethernet before an unknown adapter, Tailscale 100.x last', () {
      final out = rankHubAddresses(const [
        InterfaceAddress('Tailscale', '100.101.102.103'),
        InterfaceAddress('Some adapter', '10.0.0.7'),
        InterfaceAddress('Ethernet 2', '192.168.1.20'),
      ], 'pc');
      expect(out, ['192.168.1.20', '10.0.0.7', '100.101.102.103', 'pc.local']);
    });

    test('loopback, link-local, duplicates and non-IPv4 are dropped', () {
      final out = rankHubAddresses(const [
        InterfaceAddress('Loopback', '127.0.0.1'),
        InterfaceAddress('Ethernet', '169.254.157.96'),
        InterfaceAddress('Wi-Fi', '192.168.5.190'),
        InterfaceAddress('Wi-Fi 2', '192.168.5.190'),
        InterfaceAddress('Wi-Fi', 'fe80::1'),
      ], 'Mac.local');
      expect(out, ['192.168.5.190', 'Mac.local']);
    });

    test('no host name: no name entry', () {
      expect(rankHubAddresses(const [], '  '), isEmpty);
    });
  });

  group('mergeHubAddresses', () {
    test('the address that worked first, then the reported ones; old IP '
        'addresses go, names stay', () {
      final out = mergeHubAddresses(
        reached: '192.168.5.190',
        reported: const ['192.168.5.190', '10.2.0.2', 'pc.local'],
        stored: const ['192.168.5.196', 'my-pc.example', 'pc.local'],
      );
      expect(out, ['192.168.5.190', '10.2.0.2', 'pc.local', 'my-pc.example']);
    });

    test('a reached name (the .local one) stays first', () {
      final out = mergeHubAddresses(
        reached: 'pc.local',
        reported: const ['192.168.0.9', 'pc.local'],
        stored: const ['192.168.5.196', 'pc.local'],
      );
      expect(out, ['pc.local', '192.168.0.9']);
    });

    test('capped', () {
      final out = mergeHubAddresses(
        reached: null,
        reported: [for (var i = 1; i <= 20; i++) '10.0.0.$i'],
        stored: const [],
      );
      expect(out, hasLength(kMaxPeerAddresses));
      expect(out.first, '10.0.0.1');
    });
  });

  group('sweepSubnets', () {
    test('an iPhone searches its Wi-Fi only (no mobile data, no tunnel)', () {
      expect(
        sweepSubnets(const [
          InterfaceAddress('pdp_ip0', '10.45.3.9'),
          InterfaceAddress('en0', '192.168.5.33'),
          InterfaceAddress('utun3', '10.2.0.2'),
          InterfaceAddress('ipsec0', '172.16.0.2'),
        ]),
        ['192.168.5'],
      );
    });

    test('an Android phone and a PC: Wi-Fi / Ethernet, private ranges only',
        () {
      expect(
        sweepSubnets(const [
          InterfaceAddress('rmnet_data0', '10.20.30.40'),
          InterfaceAddress('wlan0', '10.0.1.15'),
          InterfaceAddress('Ethernet', '172.20.4.2'),
          InterfaceAddress('Wi-Fi', '100.70.1.2'), // carrier / Tailscale range
          InterfaceAddress('Wi-Fi', '8.8.8.8'), // public: never searched
          InterfaceAddress('ProtonVPN', '10.2.0.2'),
          InterfaceAddress('vEthernet (WSL)', '172.28.48.1'),
          InterfaceAddress('wlan1', '10.0.1.99'), // same /24: once
        ]),
        ['10.0.1', '172.20.4'],
      );
    });
  });

  test('the network signature changes with the addresses only', () {
    const a = [
      InterfaceAddress('en0', '192.168.5.33'),
      InterfaceAddress('utun3', '10.2.0.2'),
    ];
    final reordered = [a[1], a[0]];
    expect(networkSignature(a), networkSignature(reordered));
    expect(
      networkSignature(a),
      isNot(networkSignature(const [InterfaceAddress('en0', '192.168.5.33')])),
    );
  });

  group('SyncHello addresses', () {
    test('round trip; an old hello without them reads as empty', () {
      const h = SyncHello(
        deviceId: 'd',
        schemaVersion: 1,
        seq: 2,
        addresses: ['192.168.5.190', 'pc.local'],
      );
      expect(SyncHello.fromJson(h.toJson()).addresses, h.addresses);
      expect(
        SyncHello.fromJson(const {'device': 'd', 'schema': 1, 'seq': 2})
            .addresses,
        isEmpty,
      );
      expect(
        const SyncHello(deviceId: 'd', schemaVersion: 1, seq: 2).toJson(),
        isNot(contains('addrs')),
      );
    });

    test('junk in addrs is dropped and the list is capped', () {
      final h = SyncHello.fromJson({
        'device': 'd',
        'schema': 1,
        'seq': 2,
        'addrs': [
          '',
          7,
          null,
          'x' * 300,
          for (var i = 0; i < 40; i++) '10.0.0.$i',
        ],
      });
      expect(h.addresses, hasLength(kMaxHelloAddresses));
      expect(h.addresses.first, '10.0.0.0');
    });

    test('addrs that is not a list is ignored', () {
      expect(
        SyncHello.fromJson(const {
          'device': 'd',
          'schema': 1,
          'seq': 2,
          'addrs': 'x',
        }).addresses,
        isEmpty,
      );
    });
  });
}
