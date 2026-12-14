import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../perf/perf_log.dart';
import '../runtime/runtime_layout.dart';
import 'connector_settings.dart';
import 'mcp_proxy.dart';
import 'nango_client.dart';

/// Turns the user's Nango connections into MCP servers the agent can call.
///
/// One server per integration, named after the integration: the model sees
/// `github__list_issues`, not `nango_execute`. That needs a session per integration
/// with its tools pinned, because Nango sessions list nothing by default.
class AgentMcp {
  AgentMcp({
    required this.settings,
    required this.layout,
    Future<bool> Function(String url, String token)? probe,
  }) : _probe = probe ?? _reachable;

  final ConnectorSettings settings;
  final RuntimeLayout layout;
  final Future<bool> Function(String url, String token) _probe;

  /// The soonest expiry among the sessions written; null until a write happens.
  DateTime? _expiresAt;

  /// True when the last write actually changed mcp.json. Pi watches that file,
  /// so an identical rewrite would reload the MCP layer for nothing.
  bool changed = false;

  /// Reachability is stable for the life of this harness; do not pay a network
  /// round trip for every connector on every write.
  final Map<String, bool> _reachableCache = {};

  /// One loopback proxy per server. Pi holds the proxy URL; the app holds the
  /// Nango session token and makes the upstream request.
  final List<McpProxy> _proxies = [];

  /// True when the sessions are close enough to expiry that Pi must be restarted:
  /// Pi reads mcp.json once per process, so a fresh file alone changes nothing.
  Future<bool> refreshIfNeeded({Duration margin = const Duration(minutes: 5)}) async {
    final expiry = _expiresAt;
    if (expiry == null) return false;
    if (DateTime.now().isBefore(expiry.subtract(margin))) return false;
    debugPrint('agent mcp: sessions expiring, re-minting');
    return await write() > 0;
  }

  File get _configFile => File('${layout.rootfs}/root/.pi/agent/mcp.json');

  /// Writes the config and returns how many servers it holds. Never throws: a Nango
  /// outage must not stop the user talking to their agent.
  Future<int> write() async {
    changed = false;
    final clock = Stopwatch()..start();
    await _stopProxies();
    final client = await settings.client();
    if (client == null) {
      // A Keystore timeout lands here; without a row it is invisible.
      PerfLog.span(
        'mcp',
        'mint',
        ms: clock.elapsedMilliseconds,
        meta: {'servers': 0, 'noClient': true},
      );
      if (_configFile.existsSync()) {
        _deleteConfig();
        changed = true;
      }
      return 0;
    }

    try {
      final connections = await client.connections();
      if (connections.isEmpty) {
        if (_configFile.existsSync()) {
          _deleteConfig();
          changed = true;
        }
        return 0;
      }

      // One server per connection: work and personal GitHub are two different
      // authorizations, and keeping only the first silently loses the second.
      // Sorting by id keeps the names stable from one write to the next.
      final selected = [
        for (final connection in connections)
          if (connection.integration.isNotEmpty) connection,
      ]..sort((a, b) => a.id.compareTo(b.id));
      final servers = <String, Object?>{};
      DateTime? soonest;
      final seen = <String, int>{};
      for (final connection in selected) {
        final integration = connection.integration;
        final index = (seen[integration] ?? 0) + 1;
        seen[integration] = index;
        final name = index == 1 ? integration : '$integration-$index';
        try {
          final tools = await client.integrationTools(integration);
          // Every tool is pinned. Codemode keeps the schemas out of context (the model
          // finds them through searchTools), so a cap only made writes unreachable.
          final pinned = rankTools(tools, limit: tools.length);
          final session = await client.createAgentSession(
            integration: integration,
            connectionId: connection.id,
            pinnedTools: pinned,
          );
          final url = normalizeMcpUrl(session.mcpUrl, baseUrl: settings.baseUrl);
          final reachable = url == null
              ? false
              : _reachableCache[url] ?? await _probe(url, session.sessionToken);
          if (url != null) _reachableCache[url] = reachable;
          if (url == null || session.sessionToken.isEmpty || !reachable) {
            debugPrint('agent mcp: $name is not reachable at "${session.mcpUrl}"');
            continue;
          }
          final proxy = McpProxy(target: Uri.parse(url), token: session.sessionToken);
          await proxy.start();
          _proxies.add(proxy);
          final expiry = session.expiresAt;
          if (soonest == null || expiry.isBefore(soonest)) soonest = expiry;
          servers[name] = {
            'url': proxy.url,
            // `codemode` exposure is what pairs with codemode.mode=only: Pi lists the
            // server in the system prompt's mcp_servers section, and the model reaches
            // the tools through searchTools/describeTool inside a script. 'direct' would
            // declare them, which mode=only then hides — invisible either way.
            'exposure': 'codemode',
            'description': '$name: ${pinned.length} tools via Nango',
          };
          debugPrint('agent mcp: $name -> ${pinned.length} tools');
        } on NangoException catch (e) {
          // One integration failing must not take the others with it.
          debugPrint('agent mcp: $name failed: ${e.message}');
        }
      }

      if (servers.isEmpty) {
        _expiresAt = null;
        if (_configFile.existsSync()) {
          _configFile.deleteSync();
          changed = true;
        }
        return 0;
      }
      final encoded =
          const JsonEncoder.withIndent('  ').convert({'mcpServers': servers});
      final previous =
          _configFile.existsSync() ? _configFile.readAsStringSync() : null;
      if (encoded != previous) {
        _configFile.parent.createSync(recursive: true);
        _configFile.writeAsStringSync(encoded);
        changed = true;
      }
      _expiresAt = soonest;
      return servers.length;
    } catch (e) {
      debugPrint('agent mcp: could not reach Nango: $e');
      return 0;
    } finally {
      client.close();
      PerfLog.span(
        'mcp',
        'mint',
        ms: clock.elapsedMilliseconds,
        meta: {'servers': _proxies.length, 'changed': changed},
      );
    }
  }

  /// A relative mcp_url is resolved against Nango; localhost is not reachable
  /// from the guest, and an empty/invalid URL must never be written to mcp.json.
  static String? normalizeMcpUrl(String raw, {String? baseUrl}) {
    final text = raw.trim();
    if (text.isEmpty) return null;
    final base = baseUrl == null ? null : Uri.tryParse(baseUrl);
    final uri = base != null && !text.contains('://') ? base.resolve(text) : Uri.tryParse(text);
    if (uri == null || uri.host.isEmpty) return null;
    if (uri.scheme != 'http' && uri.scheme != 'https') return null;
    final host = uri.host.toLowerCase();
    if (host == 'localhost' || host == '127.0.0.1' || host == '::1') return null;
    return uri.toString();
  }

  /// Any HTTP response means the server is there; a 401/405 is not a reason to
  /// hide it. A refused socket is: Pi aborts the whole turn on it.
  static Future<bool> _reachable(String url, String token) async {
    final uri = Uri.tryParse(url);
    if (uri == null) return false;
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 3);
    try {
      final request = await client.openUrl('GET', uri);
      request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
      final response = await request.close().timeout(const Duration(seconds: 4));
      await response.drain<void>();
      return true;
    } catch (e) {
      debugPrint('agent mcp: reachability check failed: $e');
      return false;
    } finally {
      client.close(force: true);
    }
  }

  Future<void> dispose() async {
    await _stopProxies();
  }

  Future<void> _stopProxies() async {
    final proxies = _proxies.toList(growable: false);
    _proxies.clear();
    for (final proxy in proxies) {
      await proxy.stop();
    }
  }

  void _deleteConfig() {
    if (_configFile.existsSync()) _configFile.deleteSync();
  }
}


/// Scores a tool by what it is likely to be asked to do: an integration's
/// administrative tail reads much like its useful head, and `actions_delete_` sorts
/// before `issues_list_`.
///
/// Reads score highest, writes next, unknown tools in the middle, and anything that
/// destroys data last — an agent that cannot list issues is useless, and one that
/// starts by deleting a repository is worse than useless. No limit by default: every
/// tool is pinned, and ranking only decides the order they are listed in.
List<String> rankTools(List<String> tools, {int? limit}) {
  const read = ['list', 'get', 'search', 'find', 'fetch', 'read', 'show', 'describe'];
  const write = ['create', 'update', 'add', 'comment', 'post', 'send', 'write', 'set', 'edit'];
  const destructive = [
    'delete', 'remove', 'destroy', 'archive', 'transfer', 'rename', 'purge', 'revoke', 'reset',
  ];

  /// Whole words only: reset_database is destructive because of reset, not a
  /// write because it happens to contain set.
  Set<String> words(String name) => name
      .replaceAllMapped(RegExp(r'([a-z0-9])([A-Z])'), (m) => '${m[1]}_${m[2]}')
      .toLowerCase()
      .split(RegExp(r'[^a-z0-9]+'))
      .where((word) => word.isNotEmpty)
      .toSet();

  int score(String name) {
    final parts = words(name);
    if (parts.any(destructive.contains)) return -10;
    if (parts.any(read.contains)) return 10;
    if (parts.any(write.contains)) return 5;
    return 0;
  }

  final ranked = [...tools]
    ..sort((a, b) {
      final byScore = score(b).compareTo(score(a));
      return byScore != 0 ? byScore : a.compareTo(b);
    });
  return ranked.take(limit ?? ranked.length).toList(growable: false);
}
