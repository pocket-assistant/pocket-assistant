# lib/connectors — MCP sessions and connectors

- `agent_mcp.dart` mints Nango MCP sessions and writes `mcp.json` into the guest. Write it **before** Pi starts; `write()` compares the encoded JSON and skips an identical rewrite. Each sync starts fresh proxies on random loopback ports, so with any server the JSON almost always changes and `changed` restarts Pi.
- Chat listens to `ConnectorSettings` and restarts Pi once after a connector change. A background worker reads `mcp.json` once at process start, so a connector change does not reach an already-warm worker until it is rebuilt.
- Relative `mcp_url`s are resolved against Nango. A server that fails the reachability probe is omitted rather than left to fail in every turn.
- Each server is fronted by a loopback `McpProxy`: the guest gets a `127.0.0.1` URL and never the Nango session token. The proxy makes the upstream call, so the token stays in the app.
- Connector tools are pinned to the connector's own set (all 53, not the first 25), and `codemode` is on: the model sees server lines and calls `searchTools`/`describeTool`, so tool schemas are not pasted into the prompt.
- A new connector has to appear in the connectors screen, the settings sheet, and the handbook; the list is data, not three hand-written switches.

Tests: `test/agent_mcp_test.dart`, `test/mcp_proxy_test.dart`, `test/connectors_screen_test.dart`, `test/connector_settings_test.dart`.
