import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';

/// Tailscale hands out addresses from 100.64.0.0/10 (CGNAT).
bool isTailscaleIpv4(String value) {
  final address = InternetAddress.tryParse(value.trim());
  if (address == null || address.type != InternetAddressType.IPv4) {
    return false;
  }
  final bytes = address.rawAddress;
  return bytes.length == 4 &&
      bytes[0] == 100 &&
      bytes[1] >= 64 &&
      bytes[1] <= 127;
}

/// Interfaces that carry a tailnet address. Carrier CGNAT on rmnet is also in
/// 100.64/10, so the range alone names the wrong interface.
bool isTailnetInterface(String name) {
  final lower = name.toLowerCase();
  return lower.startsWith('tailscale') || lower.startsWith('tun');
}

/// The phone's Tailscale IPv4, or null while the tailnet is down.
Future<String?> detectTailscaleAddress() async {
  try {
    final interfaces = await NetworkInterface.list(
      type: InternetAddressType.IPv4,
      includeLoopback: false,
      includeLinkLocal: false,
    );
    for (final interface in interfaces) {
      if (!isTailnetInterface(interface.name)) continue;
      for (final address in interface.addresses) {
        if (isTailscaleIpv4(address.address)) return address.address;
      }
    }
  } catch (e) {
    debugPrint('devtools: address detection failed: $e');
  }
  return null;
}

/// Exposes the phone's loopback adb server on a tailnet address.
///
/// No longer on the device-tools path: pocketd serves typed routes through
/// the bundled adb client, and only [detectTailscaleAddress] is still used by
/// it. Kept as the pairing-era fallback.
///
/// adb will not bind anything but loopback, so the server stays on
/// 127.0.0.1:5038 and this relay is the only listener on the tailnet. Each
/// accepted socket is pumped to the loopback server; one broken connection
/// never takes the relay down.
class RemoteAdbRelay {
  RemoteAdbRelay({
    required this.host,
    required this.port,
    int? targetPort,
    this.allowNonTailnet = false,
  }) : targetPort = targetPort ?? port;

  /// Raw sockets are used so a FIN can be propagated instead of destroying
  /// both peers; each connection holds two.
  static const maxConnections = 8;

  /// Interface to listen on. Never the wildcard: the ACL is the only gate.
  final String host;

  final int port;

  /// Where each accepted connection is forwarded; always loopback.
  final int targetPort;

  /// Tests only. The app must not expose the loopback server on Wi-Fi even if
  /// the address field is edited.
  final bool allowNonTailnet;

  RawServerSocket? _server;
  final _pairs = <_Pair>{};
  int _connecting = 0;

  bool get running => _server != null;

  /// The port actually bound; differs from [port] when 0 was requested.
  int get boundPort => _server?.port ?? port;

  Future<void> start() async {
    if (_server != null) return;
    final name = host.trim();
    if (name.isEmpty) throw ArgumentError.value(host, 'host', 'no address');
    final parsed = InternetAddress.tryParse(name);
    if (parsed != null &&
        (parsed.address == '0.0.0.0' || parsed.address == '::')) {
      throw ArgumentError.value(host, 'host', 'refusing the wildcard address');
    }
    if (!allowNonTailnet && !isTailscaleIpv4(name)) {
      throw ArgumentError.value(
        host,
        'host',
        'only a Tailscale 100.64/10 address is shared',
      );
    }
    final server = await RawServerSocket.bind(name, port);
    _server = server;
    server.listen(
      (client) => unawaited(_accept(client)),
      onError: (Object error) => debugPrint('devtools: relay accept: $error'),
    );
  }

  Future<void> stop() async {
    final server = _server;
    _server = null;
    await server?.close();
    for (final pair in _pairs.toList()) {
      _destroy(pair);
    }
  }

  Future<void> _accept(RawSocket client) async {
    // Accepted sockets arrive faster than they connect, so count both.
    if (_pairs.length + _connecting >= maxConnections) {
      debugPrint('devtools: relay full, refusing connection');
      unawaited(client.close());
      return;
    }
    _connecting++;
    RawSocket? upstream;
    try {
      upstream = await RawSocket.connect(
        InternetAddress.loopbackIPv4,
        targetPort,
      );
    } catch (e) {
      debugPrint('devtools: relay target unavailable: $e');
    } finally {
      _connecting--;
    }
    // stop() can land while the upstream connect was in flight.
    if (upstream == null || _server == null) {
      unawaited(client.close());
      unawaited(upstream?.close());
      return;
    }
    late final _Pair pair;
    pair = _Pair(client, upstream, () => _pairs.remove(pair));
    _pairs.add(pair);
    pair.start();
  }

  void _destroy(_Pair pair) => pair.close();
}

/// One direction of a relayed connection.
///
/// adb half-closes after a request and still sends its reply, so a FIN is
/// forwarded as a shutdown and not a destroy. RawSocket.write also returns
/// short when the kernel buffer is full; the remainder is queued and the read
/// side is paused past [_maxPending], so a slow tailnet never truncates a pull.
class _Pipe {
  _Pipe(this.pair, this.from, this.to);

  static const _maxPending = 1 << 20;

  final _Pair pair;
  final RawSocket from;
  final RawSocket to;

  final _pending = <int>[];
  int _offset = 0;
  bool _reading = true;
  bool _done = false;

  void start() {
    to.writeEventsEnabled = false;
    from.listen(
      _onEvent,
      onError: (Object error) {
        debugPrint('devtools: relay pump: $error');
        pair.close();
      },
    );
  }

  void _onEvent(RawSocketEvent event) {
    switch (event) {
      case RawSocketEvent.read:
        final data = from.read();
        if (data == null || data.isEmpty) return;
        _pending.addAll(data);
        _flush();
        if (_pending.length - _offset >= _maxPending) {
          from.readEventsEnabled = false;
        }
      case RawSocketEvent.write:
        // A socket's events arrive on its own stream, which is this pipe's
        // read side; the pipe that writes there is the one to flush.
        pair.writeReady(from);
      case RawSocketEvent.readClosed:
      case RawSocketEvent.closed:
        _reading = false;
        _flush();
    }
  }

  void _flush() {
    if (_done) return;
    while (_offset < _pending.length) {
      final int written;
      try {
        written = to.write(_pending, _offset, _pending.length - _offset);
      } catch (e) {
        debugPrint('devtools: relay write: $e');
        pair.close();
        return;
      }
      if (written <= 0) break;
      _offset += written;
    }
    if (_offset >= _pending.length) {
      _pending.clear();
      _offset = 0;
      to.writeEventsEnabled = false;
      if (!from.readEventsEnabled) {
        from.readEventsEnabled = true;
      }
      if (!_reading) _finish();
      return;
    }
    // The peer is not draining yet; its write event retries the flush.
    to.writeEventsEnabled = true;
  }

  void _finish() {
    _done = true;
    try {
      to.shutdown(SocketDirection.send);
    } catch (e) {
      debugPrint('devtools: relay shutdown: $e');
      pair.close();
      return;
    }
    pair.directionDone(this);
  }
}

class _Pair {
  _Pair(this.client, this.upstream, this.onClosed);

  final RawSocket client;
  final RawSocket upstream;
  final void Function() onClosed;
  final _pipes = <_Pipe>[];
  bool _clientDone = false;
  bool _upstreamDone = false;
  bool _closed = false;

  bool get closed => _closed;

  void start() {
    _pipes
      ..add(_Pipe(this, client, upstream)..start())
      ..add(_Pipe(this, upstream, client)..start());
  }

  /// The socket became writable: flush the pipe that writes into it.
  void writeReady(RawSocket socket) {
    for (final pipe in _pipes.toList()) {
      if (identical(pipe.to, socket)) pipe._flush();
    }
  }

  /// A FIN closes one direction; the pair ends when both have finished.
  void directionDone(_Pipe pipe) {
    _pipes.remove(pipe);
    if (identical(pipe.from, client)) {
      _clientDone = true;
    } else {
      _upstreamDone = true;
    }
    if (_clientDone && _upstreamDone) close();
  }

  void close() {
    if (_closed) return;
    _closed = true;
    _pipes.clear();
    unawaited(client.close());
    unawaited(upstream.close());
    onClosed();
  }
}
