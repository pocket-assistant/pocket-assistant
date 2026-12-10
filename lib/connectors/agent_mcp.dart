import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../runtime/runtime_layout.dart';
import 'connector_settings.dart';
import 'nango_client.dart';

/// Turns the user's Nango connections into MCP servers the agent can call.
///
/// One server per integration, named after the integration: the model sees
/// `github__list_issues`, not `nango_execute`. That needs a session per integration
/// with its tools pinned, because Nango sessions list nothing by default.
class AgentMcp {
  AgentMcp({required this.settings, required this.layout, this.maxToolsPerIntegration = 25});

  final ConnectorSettings settings;
  final RuntimeLayout layout;

  /// Pinned tools are in the model's context from the first token, so an integration
  /// with 120 tools would crowd out the conversation. The cap picks the tools most
  /// likely to answer a request, not the 25 that sort first.
  final int maxToolsPerIntegration;

  /// The soonest expiry among the sessions written; null until a write happens.
  DateTime? _expiresAt;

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
    final client = await settings.client();
    if (client == null) return 0;

    try {
      final connections = await client.connections();
      if (connections.isEmpty) {
        _deleteConfig();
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
          final pinned = rankTools(tools, limit: maxToolsPerIntegration);
          final session = await client.createAgentSession(
            integration: integration,
            connectionId: connection.id,
            pinnedTools: pinned,
          );
          if (session.mcpUrl.isEmpty || session.sessionToken.isEmpty) continue;
          final expiry = session.expiresAt;
          if (soonest == null || expiry.isBefore(soonest)) soonest = expiry;
          servers[name] = {
            'url': session.mcpUrl,
            // The session token is short-lived and scoped to this integration; it is
            // written literally because the file already lives inside the guest.
            'headers': {'Authorization': 'Bearer ${session.sessionToken}'},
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
        _deleteConfig();
        return 0;
      }
      _configFile.parent.createSync(recursive: true);
      _configFile.writeAsStringSync(const JsonEncoder.withIndent('  ').convert({'mcpServers': servers}));
      _expiresAt = soonest;
      return servers.length;
    } catch (e) {
      debugPrint('agent mcp: could not reach Nango: $e');
      return 0;
    } finally {
      client.close();
    }
  }

  void _deleteConfig() {
    if (_configFile.existsSync()) _configFile.deleteSync();
  }
}


/// Scores a tool by what it is likely to be asked to do, because the alphabetical
/// twenty-five of a 120-tool integration are mostly administrative: `actions_delete_`
/// sorts before `issues_list_`.
///
/// Reads score highest, writes next, unknown tools in the middle, and anything that
/// destroys data last — an agent that cannot list issues is useless, and one that
/// starts by deleting a repository is worse than useless.
List<String> rankTools(List<String> tools, {int limit = 25}) {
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
  return ranked.take(limit).toList(growable: false);
}
