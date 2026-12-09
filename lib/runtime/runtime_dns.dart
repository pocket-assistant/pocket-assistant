import 'dart:io';

import 'runtime_installer.dart';
import 'runtime_layout.dart';

/// Public resolvers used when Android's own DNS cannot be read. They are a
/// fallback, not a policy: the guest should use the DNS of the network the phone
/// is actually on, otherwise a captive portal or a split-horizon LAN name
/// resolves differently inside the runtime than outside it.
const fallbackDnsServers = <String>['1.1.1.1', '8.8.8.8'];

/// How the installer asks the platform for DNS. Injected in tests so the guest
/// resolver can be exercised without a device.
typedef DnsServersLookup = Future<List<String>> Function();

/// Keeps `<rootfs>/etc/resolv.conf` usable.
///
/// The pinned ubuntu-base tarball ships a 0-byte `/etc/resolv.conf`. Nothing in
/// the image generates it, and PRoot does not translate DNS: the file inside the
/// rootfs is exactly what the guest libc reads. Left empty, every name lookup
/// fails with "Temporary failure in name resolution" even though the phone has
/// working networking, which reads like a provider/API-key problem rather than a
/// packaging one.
class RuntimeDns {
  RuntimeDns(this.layout, {this.lookup});

  final RuntimeLayout layout;
  final DnsServersLookup? lookup;

  static final _nameserverLine = RegExp(
    r'^\s*nameserver\s+(\S+)\s*$',
    multiLine: true,
  );

  File get file => File(layout.resolvConf);

  List<String> read() {
    if (!file.existsSync()) return const [];
    try {
      return _nameserverLine
          .allMatches(file.readAsStringSync())
          .map((m) => m.group(1)!)
          .where(isValidDnsServer)
          .toList(growable: false);
    } on FileSystemException {
      return const [];
    }
  }

  bool get isUsable => read().isNotEmpty;

  /// Ensures the file has at least one nameserver. Returns what is now in it.
  ///
  /// [force] re-reads the platform's resolver list, which matters when the phone
  /// changes networks: the addresses written at install time are stale after a
  /// move from Wi-Fi to cellular. A failed platform lookup is not fatal, because
  /// a public resolver is still better than an empty file.
  Future<List<String>> ensure({bool force = false}) async {
    final current = read();
    if (current.isNotEmpty && !force) return current;

    final servers = <String>[];
    void addAll(Iterable<String> candidates) {
      for (final candidate in candidates) {
        if (!isValidDnsServer(candidate)) continue;
        if (servers.contains(candidate)) continue;
        servers.add(candidate);
      }
    }

    try {
      final resolve = lookup ?? const RuntimeChannel().dnsServers;
      addAll(await resolve());
    } catch (_) {
      // The platform did not answer; fall through to the public fallback. This
      // must not abort an install: DNS is repairable, the rootfs is not.
    }
    addAll(fallbackDnsServers);

    final chosen = servers.take(4).toList(growable: false);
    _write(chosen);
    return chosen;
  }

  void _write(List<String> servers) {
    final target = file;
    target.parent.createSync(recursive: true);
    // ubuntu-base has a regular empty file, but an image with systemd-resolved
    // would symlink it to /run/..., which does not exist inside a PRoot guest.
    // Replacing the link with a real file is what keeps the write from landing
    // on a dangling path.
    if (FileSystemEntity.isLinkSync(target.path)) Link(target.path).deleteSync();

    final content = StringBuffer()
      ..writeln('# Written by Pocket Assistant. Edited on every runtime start.')
      ..writeln(
        '# The host network\'s resolvers come first; public ones are a fallback.',
      );
    for (final server in servers) {
      content.writeln('nameserver $server');
    }
    content.writeln('options ndots:1 timeout:5 attempts:2');

    final tmp = File('${target.path}.tmp');
    tmp.writeAsStringSync(content.toString(), flush: true);
    tmp.renameSync(target.path);
  }
}

/// Rejects loopback and the "no address" placeholders; accepts IPv4 and IPv6,
/// including the `%wlan0` scope suffix Android puts on link-local IPv6.
bool isValidDnsServer(String value) {
  final server = value.trim();
  if (server.isEmpty) return false;
  if (server == '0.0.0.0' || server == '::' || server == '::1') return false;
  if (server.startsWith('127.')) return false;

  final ipv4 = RegExp(r'^(\d{1,3})\.(\d{1,3})\.(\d{1,3})\.(\d{1,3})$');
  final v4 = ipv4.firstMatch(server);
  if (v4 != null) {
    for (var i = 1; i <= 4; i++) {
      if (int.parse(v4.group(i)!) > 255) return false;
    }
    return true;
  }

  final ipv6 = RegExp(r'^[0-9a-fA-F:]+(%[A-Za-z0-9_.-]+)?$');
  return server.contains(':') && ipv6.hasMatch(server);
}
