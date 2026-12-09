import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pocketassistant/runtime/runtime_dns.dart';
import 'package:pocketassistant/runtime/runtime_layout.dart';

RuntimeLayout layoutAt(Directory data) =>
    RuntimeLayout(dataDir: data, nativeLibraryDir: '${data.path}/libs');

void main() {
  late Directory data;
  late RuntimeLayout layout;

  setUp(() {
    data = Directory.systemTemp.createTempSync('runtime_dns');
    layout = layoutAt(data);
    Directory('${layout.rootfs}/etc').createSync(recursive: true);
  });
  tearDown(() => data.deleteSync(recursive: true));

  File resolv() => File(layout.resolvConf);

  test(
    'the pinned image ships an empty resolv.conf and it is healed',
    () async {
      resolv().writeAsStringSync('');
      expect(RuntimeDns(layout, lookup: () async => []).isUsable, isFalse);

      final written = await RuntimeDns(layout, lookup: () async => []).ensure();

      expect(written, fallbackDnsServers);
      expect(resolv().readAsStringSync(), contains('nameserver 1.1.1.1'));
      expect(resolv().readAsStringSync(), contains('nameserver 8.8.8.8'));
    },
  );

  test('the device resolver is preferred and deduplicated', () async {
    final written = await RuntimeDns(
      layout,
      lookup: () async => ['192.168.1.1', '8.8.8.8', '192.168.1.1'],
    ).ensure();

    expect(written, ['192.168.1.1', '8.8.8.8', '1.1.1.1']);
    expect(
      resolv().readAsStringSync().indexOf('192.168.1.1'),
      lessThan(resolv().readAsStringSync().indexOf('1.1.1.1')),
    );
  });

  test('a platform lookup failure still produces a usable file', () async {
    final written = await RuntimeDns(
      layout,
      lookup: () async => throw const SocketException('no network'),
    ).ensure();

    expect(written, fallbackDnsServers);
  });

  test('an existing usable file is not rewritten unless forced', () async {
    resolv()
      ..parent.createSync(recursive: true)
      ..writeAsStringSync('nameserver 10.0.0.1\n');

    final kept = await RuntimeDns(
      layout,
      lookup: () async => ['1.1.1.1'],
    ).ensure();
    expect(kept, ['10.0.0.1']);

    final forced = await RuntimeDns(
      layout,
      lookup: () async => ['10.0.0.2'],
    ).ensure(force: true);
    expect(forced.first, '10.0.0.2');
    expect(resolv().readAsStringSync(), isNot(contains('10.0.0.1')));
  });

  test('a dangling symlink is replaced with a real file', () async {
    resolv().parent.createSync(recursive: true);
    Link(layout.resolvConf).createSync('/run/systemd/resolve/stub-resolv.conf');

    await RuntimeDns(layout, lookup: () async => []).ensure();

    expect(FileSystemEntity.isLinkSync(layout.resolvConf), isFalse);
    expect(resolv().readAsStringSync(), contains('nameserver 1.1.1.1'));
  });

  test('loopback and placeholder addresses are rejected', () {
    for (final bad in ['127.0.0.1', '0.0.0.0', '::1', '::', '', 'nonsense']) {
      expect(isValidDnsServer(bad), isFalse, reason: bad);
    }
    for (final good in ['1.1.1.1', '2606:4700:4700::1111', 'fe80::1%wlan0']) {
      expect(isValidDnsServer(good), isTrue, reason: good);
    }
  });
}
