import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pocketassistant/devtools/remote_adb_relay.dart';

void main() {
  test('tailnet addresses are 100.64.0.0/10', () {
    expect(isTailscaleIpv4('100.64.0.1'), isTrue);
    expect(isTailscaleIpv4('100.127.255.255'), isTrue);
    expect(isTailscaleIpv4('100.128.0.1'), isFalse);
    expect(isTailscaleIpv4('100.63.0.1'), isFalse);
    expect(isTailscaleIpv4('192.168.1.2'), isFalse);
  });

  test('only the tailscale and tun interfaces are considered', () {
    expect(isTailnetInterface('tailscale0'), isTrue);
    expect(isTailnetInterface('Tailscale'), isTrue);
    expect(isTailnetInterface('tun0'), isTrue);
    expect(isTailnetInterface('rmnet_data0'), isFalse);
    expect(isTailnetInterface('wlan0'), isFalse);
  });

  test('refuses the wildcard address', () async {
    final relay = RemoteAdbRelay(host: '0.0.0.0', port: 0);
    await expectLater(relay.start(), throwsArgumentError);
  });

  test('refuses anything but a tailnet address', () async {
    for (final host in ['192.168.1.5', 'example.com', '::']) {
      final relay = RemoteAdbRelay(host: host, port: 0);
      await expectLater(
        relay.start(),
        throwsA(isA<ArgumentError>()),
        reason: host,
      );
      expect(relay.running, isFalse, reason: host);
    }
  });

  test('forwards loopback traffic and stops', () async {
    final echo = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => echo.close());
    echo.listen((socket) {
      socket.listen(socket.add, onDone: socket.destroy);
    });

    final relay = RemoteAdbRelay(
      host: '127.0.0.1',
      port: 0,
      targetPort: echo.port,
      allowNonTailnet: true,
    );
    await relay.start();
    addTearDown(relay.stop);
    expect(relay.running, isTrue);
    expect(relay.boundPort, isNot(0));

    final client = await Socket.connect(
      InternetAddress.loopbackIPv4,
      relay.boundPort,
    );
    final reply = Completer<List<int>>();
    final subscription = client.listen(
      reply.complete,
      onError: reply.completeError,
    );
    client.add(utf8.encode('ping'));
    expect(
      utf8.decode(await reply.future.timeout(const Duration(seconds: 5))),
      'ping',
    );
    await subscription.cancel();
    client.destroy();
  });

  test('a half-closed request still receives its reply', () async {
    // adb exec-out and pull half-close after the request; the reply comes
    // after the FIN and must not be truncated.
    final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(server.close);
    server.listen((socket) {
      final request = <int>[];
      socket.listen(
        request.addAll,
        onDone: () {
          socket.add(utf8.encode('reply:${utf8.decode(request)}'));
          socket.close();
        },
      );
    });

    final relay = RemoteAdbRelay(
      host: '127.0.0.1',
      port: 0,
      targetPort: server.port,
      allowNonTailnet: true,
    );
    await relay.start();
    addTearDown(relay.stop);

    final client = await RawSocket.connect(
      InternetAddress.loopbackIPv4,
      relay.boundPort,
    );
    addTearDown(() => client.close());
    final received = <int>[];
    final closed = Completer<void>();
    client.listen((event) {
      if (event == RawSocketEvent.read) {
        final data = client.read();
        if (data != null) received.addAll(data);
        return;
      }
      if ((event == RawSocketEvent.readClosed ||
              event == RawSocketEvent.closed) &&
          !closed.isCompleted) {
        closed.complete();
      }
    });

    client.write(utf8.encode('ping'));
    client.shutdown(SocketDirection.send);
    await closed.future.timeout(const Duration(seconds: 5));
    expect(utf8.decode(received), 'reply:ping');
  });

  test('a slow reader still receives every byte of a large reply', () async {
    // RawSocket.write returns short once the send buffer fills, so a tailnet
    // peer slower than loopback used to truncate a pull. 8 MB is more than the
    // loopback buffers, and the reader pauses before draining.
    const size = 8 * 1024 * 1024;
    final payload = List<int>.generate(size, (i) => i & 0xff);
    final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(server.close);
    server.listen((socket) {
      socket.listen(
        (_) {},
        onDone: () {
          // Socket.add buffers, so the server needs no pump of its own.
          socket.add(payload);
          unawaited(socket.close());
        },
      );
    });

    final relay = RemoteAdbRelay(
      host: '127.0.0.1',
      port: 0,
      targetPort: server.port,
      allowNonTailnet: true,
    );
    await relay.start();
    addTearDown(relay.stop);

    final client = await RawSocket.connect(
      InternetAddress.loopbackIPv4,
      relay.boundPort,
    );
    addTearDown(() => client.close());
    client.write(utf8.encode('go'));
    client.shutdown(SocketDirection.send);

    // Do not read yet: let the relay's send buffer fill.
    await Future<void>.delayed(const Duration(milliseconds: 300));

    final received = <int>[];
    final closed = Completer<void>();
    client.listen((event) {
      if (event == RawSocketEvent.read) {
        final data = client.read();
        if (data != null) received.addAll(data);
        return;
      }
      if ((event == RawSocketEvent.readClosed ||
              event == RawSocketEvent.closed) &&
          !closed.isCompleted) {
        closed.complete();
      }
    });

    await closed.future.timeout(const Duration(seconds: 20));
    expect(received.length, size);
    expect(received.sublist(0, 4), payload.sublist(0, 4));
    expect(received.sublist(size - 4), payload.sublist(size - 4));
  });
}
