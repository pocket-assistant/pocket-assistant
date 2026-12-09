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
  /// with 120 tools would crowd out the conversation. Twenty-five is a guess that
  /// should be revisited against a real integration's tool list.
  final int maxToolsPerIntegration;

  File get _configFile => File('${layout.rootfs}/root/.pi/agent/mcp.json');

  /// Writes the config and returns how many servers it holds. Never throws: a Nango
  /// outage must not stop the user talking to their agent.
  Future<int> write() async {
    final client = await settings.client();
    if (client == null) return 0;

    try {
      final connections = await client.connections();
      final tags = {'device': settings.installId};
      final integrations = <String>{};
      for (final connection in connections) {
        if (connection.integration.isEmpty) continue;
        integrations.add(connection.integration);
        // A connection made before we tagged at birth is invisible to the tenant
        // selector, and the agent's calls fail with 'no connection in this session'
        // while the tools themselves look fine.
        if (connection.tags['device'] != settings.installId) {
          try {
            await client.tagConnection(
              connectionId: connection.id,
              integration: connection.integration,
              tags: {...connection.tags, ...tags},
            );
            debugPrint('agent mcp: tagged ${connection.integration} ${connection.id}');
          } on NangoException catch (e) {
            debugPrint('agent mcp: could not tag ${connection.id}: ${e.message}');
          }
        }
      }
      if (integrations.isEmpty) {
        _deleteConfig();
        return 0;
      }

      final servers = <String, Object?>{};
      for (final integration in integrations) {
        try {
          final tools = await client.integrationTools(integration);
          final pinned = tools.take(maxToolsPerIntegration).toList(growable: false);
          final session = await client.createAgentSession(
            tags: tags,
            integration: integration,
            pinnedTools: pinned,
          );
          if (session.mcpUrl.isEmpty || session.sessionToken.isEmpty) continue;
          servers[integration] = {
            'url': session.mcpUrl,
            // The session token is short-lived and scoped to this integration; it is
            // written literally because the file already lives inside the guest.
            'headers': {'Authorization': 'Bearer ${session.sessionToken}'},
            // `codemode` exposure is what pairs with codemode.mode=only: Pi lists the
            // server in the system prompt's mcp_servers section, and the model reaches
            // the tools through searchTools/describeTool inside a script. 'direct' would
            // declare them, which mode=only then hides — invisible either way.
            'exposure': 'codemode',
            'description': '$integration: ${pinned.length} tools via Nango',
          };
          debugPrint('agent mcp: $integration -> ${pinned.length} tools');
        } on NangoException catch (e) {
          // One integration failing must not take the others with it.
          debugPrint('agent mcp: $integration failed: ${e.message}');
        }
      }

      if (servers.isEmpty) {
        _deleteConfig();
        return 0;
      }
      _configFile.parent.createSync(recursive: true);
      _configFile.writeAsStringSync(const JsonEncoder.withIndent('  ').convert({'mcpServers': servers}));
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
