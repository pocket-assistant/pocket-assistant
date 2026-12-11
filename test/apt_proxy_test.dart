import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pocketassistant/connectors/apt_proxy.dart';

void main() {
  test('apt requests are forwarded through the app with the archive path intact', () async {
    final mirror = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    String? seenPath;
    mirror.listen((request) async {
      seenPath = request.uri.path;
      request.response.write('ok');
      await request.response.close();
    });
    addTearDown(() => mirror.close(force: true));

    final proxy = AptProxy(mirror: Uri.parse('http://127.0.0.1:${mirror.port}'));
    await proxy.start();
    addTearDown(proxy.stop);

    final client = HttpClient()
      ..findProxy = (_) => 'PROXY 127.0.0.1:${proxy.port}';
    final request = await client.getUrl(
      Uri.parse('http://ports.ubuntu.com/ubuntu-ports/dists/noble/InRelease'),
    );
    final response = await request.close();
    final body = await response.transform(SystemEncoding().decoder).join();

    expect(response.statusCode, HttpStatus.ok);
    expect(body, 'ok');
    expect(seenPath, '/ubuntu-ports/dists/noble/InRelease');
    client.close(force: true);
  });

  test('a host outside the Ubuntu archive is refused', () async {
    final proxy = AptProxy();
    await proxy.start();
    addTearDown(proxy.stop);

    final client = HttpClient()
      ..findProxy = (_) => 'PROXY 127.0.0.1:${proxy.port}';
    final request = await client.getUrl(Uri.parse('http://example.com/secret'));
    final response = await request.close();
    await response.drain<void>();

    expect(response.statusCode, HttpStatus.forbidden);
    client.close(force: true);
  });
}
