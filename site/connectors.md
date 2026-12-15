# Connectors and MCP

Connectors are how Chief acts in apps that are not on the phone. Nango holds the
authorizations; the app holds the Nango key and mints one short-lived agent
session per connected integration. The guest receives MCP servers named after
their integration, behind loopback proxies, and never receives the Nango key or
a session token.

```
Connectors screen ──► ConnectorSettings ──► NangoClient ──► api.nango.dev
                              │                                  │
                              │  connections, tools, sessions    │
                              ▼                                  ▼
                         AgentMcp ── writes ──► mcp.json ──► Pi (codemode)
                              │                                  │
                              └── McpProxy 127.0.0.1:port ◄───────┘
                                   adds the session token upstream
```

| File | Owns |
|---|---|
| `lib/connectors/connector_settings.dart` | The Nango key (Keystore), base URL, install id, git opt-in |
| `lib/connectors/nango_client.dart` | Every Nango HTTP call the app makes |
| `lib/connectors/agent_mcp.dart` | Tool selection and `mcp.json` |
| `lib/connectors/mcp_proxy.dart` | One loopback reverse proxy per MCP server |
| `lib/connectors/github_access.dart` | Installs and pre-installs `git` and `gh` |
| `lib/connectors/github_proxy.dart` | The git and API proxies for GitHub |
| `lib/connectors/apt_proxy.dart` | The package download proxy used during install |
| `lib/screens/connectors_screen.dart` | Key entry, connection list, git switch |
| `lib/screens/catalog_screen.dart` | Search and the connect flow |
| `lib/screens/connectors_settings_screen.dart` | Replace or remove the key, change the URL |

## Nango

### The key

The Nango API key is entered on the Connectors screen and stored through
`flutter_secure_storage` — the Android Keystore. The app writes only the base
URL, the install id, the git preference and the last four characters of the key
to `connectors.json` in the app support directory. A key that fails validation
is never stored: `ConnectorSettings.saveKey` calls Nango first and rethrows, so
a saved key always worked at least once.

The URL must be `https`, except for loopback, because the key is sent to it.
The default is `https://api.nango.dev`; a self-hosted instance can be entered
under **Advanced** on the first-run screen or in connector settings. Changing
the URL re-validates the stored key against the new host.

`installId` is a random 16-hex-character id generated once per install. Nango's
connect sessions require an end user even though the field is marked deprecated,
and "this phone" is the only identity the app honestly has. It is also used as a
connection tag.

### Connections and the catalog

`NangoClient.connections()` pages `GET /connections` until a short or empty
page. A row without `connection_id` is skipped: it cannot be pinned, and showing
it would produce a connection that looks healthy and fails at the agent session.

`GET /catalog` supplies the store. The screen defaults to **Works out of the
box**, hiding providers whose `setup.type` is `required` — those need your own
OAuth app registered in Nango, and sending a user into that browser flow would
end in "missing client ID, secret and/or scopes". The three setup types are:

| `setup.type` | Meaning | Can Connect work now? |
|---|---|---|
| `nango-managed-app` | Nango's own OAuth app | Yes; create with `credentials: {"type":"NANGO_MANAGED"}` |
| `none` | User authorizes or pastes a token in Connect | Yes |
| `required` | You must register an OAuth app first | No |

Connecting is two calls:

1. `ensureIntegration(provider, nangoManaged: …)` creates the integration under
   the provider's key. An existing integration is left alone, except that an
   integration created without the managed app cannot be patched into one; the
   app reports that rather than deleting an integration that user connections
   hang off.
2. `createConnectSession(endUserId: installId, tags: {'device': installId})`
   returns a `connect_link`, opened in the system browser. The app never sees
   the provider's credentials.

### Sessions

An agent session is the thing Pi connects to:

```json
{
  "tenant": { "connections": { "pinned": [
    { "integration_id": "github", "connection_id": "gh-1" }
  ] } },
  "toolset": { "github": "*" },
  "pinned_tools": { "github": ["list_issues", "get_issue"] },
  "meta_tools": { "nango_tool_search": false, "nango_execute": false }
}
```

That is `POST /sessions`, and the answer carries `session_token`, `mcp_url` and
`expires_at`. Pinning is by connection id, not by tag: a connection that predates
a tag is invisible to a tag selector while looking perfectly healthy. The meta
tools are turned off whenever a tool list is pinned, because pinning is exactly
what removes the need for Nango's own search-and-execute route.

Sessions are short-lived. If `expires_at` cannot be parsed the client assumes ten
minutes, and `NangoAgentSession.isExpired` treats the last minute as already
expired.

### Tool ranking

Nango lists every tool an integration exposes; a session pins all of them. There
is no cap: GitHub's 53 tools — reads, searches and writes — are all pinned, where
a 25-tool cap pinned the 13 `get-*` and 12 `list-*` names and dropped
`create-issue` and the rest. Order is still ranking, not alphabet:
`actions_delete_` sorts before `issues_list_`.

`rankTools()` in `lib/connectors/agent_mcp.dart` splits names on camel case and
punctuation and scores whole words:

| Class | Words | Score |
|---|---|---|
| Read | `list`, `get`, `search`, `find`, `fetch`, `read`, `show`, `describe` | +10 |
| Write | `create`, `update`, `add`, `comment`, `post`, `send`, `write`, `set`, `edit` | +5 |
| Unknown | none of the above | 0 |
| Destructive | `delete`, `remove`, `destroy`, `archive`, `transfer`, `rename`, `purge`, `revoke`, `reset` | −10 |

Words matter, not substrings: `reset_database` is destructive because of
`reset`, not a write because it happens to contain `set`. Ties fall back to
alphabetical order so the list is stable between writes. The result is a
courtesy order, not a filter: every tool is pinned, destructive ones included.

### One server per integration

The Nango integration key becomes the MCP server name. GitHub is `github`, so
the model reaches `mcp__github__list_issues`, not a Nango meta tool. The writer
iterates every connection rather than collapsing by integration — work and
personal GitHub are two authorizations, and keeping only the first silently
loses the second. Connections are sorted by id so names are stable; a second
connection to the same integration becomes `github-2`.

## AgentMcp and mcp.json

`AgentMcp` writes `rootfs/root/.pi/agent/mcp.json` — inside the guest,
`/root/.pi/agent/mcp.json`. It is created by Chat in `lib/screens/chat_screen.dart`
and built by `buildMcp()` in `lib/agent/harness_factory.dart`, which returns null
when there is no Nango key.

### Write before Pi starts

Order is load-bearing:

1. `ChatScreenState._start` builds `AgentMcp`.
2. `await mcp.write()` mints sessions, starts proxies and writes the file.
3. Only then `buildHarness` launches Pi.

Pi reads `mcp.json` once per process. Rewriting it under a running process is a
mid-session reload and collapses the toolset, so the app writes at a turn
boundary and restarts Pi immediately when the file changed.

### Change detection: proxies restart on every sync

`write()` stops the previous proxies first, then starts a new `McpProxy` for
every server, so each server URL is a fresh ephemeral loopback port. It compares
the exact encoded JSON with the current file and sets `changed` only when they
differ, but because those ports almost never repeat, the encoded JSON almost
always differs too: an identical rewrite is effectively never skipped, and
every sync that writes servers restarts the proxies and then restarts Pi. The
comparison is on the raw file, not on a port-normalised copy.

The file holds no credentials:

```json
{
  "mcpServers": {
    "github": {
      "url": "http://127.0.0.1:41237/mcp",
      "exposure": "codemode",
      "description": "github: 53 tools via Nango"
    }
  }
}
```

There is no `headers` block and no Nango token. The loopback URL is all Pi gets;
`McpProxy` adds the session token on the way out.

### Chat restarts once

Chat subscribes to `ConnectorSettings`. Changing the key or URL, flipping the
git switch, and the background git install finishing all notify it, as does a
harness rebuild. A connection added in the catalog is picked up by the next
harness build.

When a sync runs:

- `_syncMcp()` rewrites `mcp.json`, then restarts Pi **once** if `changed` is
  true.
- If a turn is in flight, it does not interrupt it. The `finally` block of the
  turn calls `_syncMcp()` again.
- A turn starting with `_mcpDirty` set tries to sync in `_prepareTurn`, but that
  runs inside `Conversation.send` after the conversation is marked busy and
  `_syncMcp()` returns while a turn is in flight. The refresh is skipped for
  that turn; `_mcpDirty` stays set, the turn's `finally` block syncs again, and
  the new tools appear on the next turn.

There is no mid-session reload. A fresh file alone changes nothing; the process
restart is what makes the new server visible.

### Session expiry refresh

Pi reads the file once per process, so a long conversation would outlive its
session tokens and the tools would go quiet. Before sending a turn, Chat calls
`refreshIfNeeded()`:

```dart
final mcp = _mcp;
if (mcp != null && await mcp.refreshIfNeeded()) {
  await conversation.restart();
}
```

The margin is five minutes. When the soonest session expiry is inside that
window, `write()` runs again and re-mints every session.
`refreshIfNeeded` returns `write() > 0`: it is true when at least one server
was written, and Chat then restarts Pi so the new tokens are read; it is false
when no server was written.

### Reachability probe

A server that is written but refuses connections makes Pi abort the whole turn,
so `write()` probes each normalized URL with a `GET` carrying the session token
before accepting it. Any HTTP response counts — a 401 or 405 still means the
server is there. A refused socket does not. Results are cached per URL for the
life of the `AgentMcp` instance; reachability is not re-checked on every
connector on every write. A server that fails is logged and left out; the other
integrations are still written.

### Relative URL normalization

Nango may return an absolute URL or a path. `normalizeMcpUrl` resolves a path
against the configured base URL, rejects empty or non-http(s) values, and refuses
`localhost`, `127.0.0.1` and `::1`. A loopback URL from Nango would point at
the phone from Nango's perspective and at the guest from ours, which is never
what was meant.

## McpProxy

One `McpProxy` per MCP server, started before its URL is written:

- Binds `InternetAddress.loopbackIPv4` on port 0. The guest reaches it because
  PRoot leaves the guest on the phone's network stack.
- `url` preserves the target path and query, so the MCP client sees the same
  endpoint shape Nango returned, but on `http://127.0.0.1:<port>`.
- For every request it copies the guest's headers except hop-by-hop ones and
  `authorization`, sets `Authorization: Bearer <session token>`, and opens the
  upstream request to the Nango URL.
- The request body is collected and sent with a content length; the response is
  streamed back with `addStream`, so long-lived SSE responses work. The
  inbound `transfer-encoding`, `content-length` and `connection` headers are
  dropped and recomputed.
- Upstream failures answer `502` with a JSON `mcp_proxy` error. The guest may
  already be gone; that is handled quietly.
- All proxies are stopped when the writer writes again and in `dispose()`.

A failure is scoped to one server. A Nango error for one integration is caught in
the write loop (`on NangoException`) and does not take the other servers with
it.

## Codemode exposure

Each server is written with `"exposure": "codemode"`. This is not cosmetic:
`PiConfig.ensureCodemodeOnly` writes `codemode.mode: only`, and that setting
hides every declared tool. `"direct"` would declare the MCP tools and then hide
them — invisible either way.

With codemode exposure, Pi lists the server in its system prompt's
`mcp_servers` section, and the model reaches the tools inside a script: it calls
`tools.searchTools` to find a tool, `tools.describeTool` to read its schema,
then calls the described tool from the same `tools` object. Pi owns the argument
shape of those calls; the app only supplies the server.

That is also why pinning the whole catalog is cheap: the context carries one
server line, not 53 tool schemas. Pi paginates `tools/list`, and codemode loads a
schema only when `describeTool` asks for it, so a large toolset costs a search
result rather than a prompt.

The model therefore may not see `mcp__*` tools as ordinary tools at all. That is
why a missing connector usually looks like "the agent does not know about
GitHub" rather than a failed tool call, and why the fix is to check `mcp.json`
and restart, not to re-prompt.

If a session is ever minted without pinned tools, Nango's meta tools stay on and
`nango_execute` wraps the provider's answer in a `nango_query_result` field.
Pocket Assistant turns `nango_tool_search` and `nango_execute` off whenever it
pins a tool list, so the normal path never produces that envelope: the model
calls the integration's tool directly and gets a named result.

## GitHub: git and gh, opt-in

The GitHub token never enters the guest. What the guest gets is a per-launch
token that only opens a loopback proxy.

### The switch

**Git & gh access** appears on the Connectors screen only when a `github`
connection exists. It is off by default. Turning it on:

1. Shows a confirmation naming the capability: clone and push to every
   repository this GitHub account can reach.
2. `GitHubAccess.verifyToken` proves the Nango key may read the access token
   before anything is installed. A 403 here means the proxy could never work.
3. `GitHubAccess.ensureInstalled` installs `git`, `gh` and
   `ca-certificates` through the app-side apt proxy.
4. `setGitAccess(true)` persists the preference, which changes the harness
   signature, so the next turn starts the proxy.

Turning it off stops the proxy on the next harness build and removes only the
files the app wrote (`.gitconfig` containing the proxy marker, the local
certificate). A user's own git config is untouched.

### Background preinstall and gitRevision

The binaries are installed before the switch is flipped. `GitHubAccess.warm`
runs at app load and again when the connection list is loaded; if the runtime is
ready, no Nango key is missing and a `github` connection exists, it installs in
the background. The switch is then a file check plus a token check.

`installed()` is two file checks (`/usr/bin/git`, `/usr/bin/gh`). Concurrent
callers share one install future. When it finishes, `settings.markGitReady()`
increments `gitRevision`. That revision is part of Chat's harness signature (only
while git access is on), so Chat restarts Pi and starts the proxy without another
settings change.

The install downloads debs with apt and extracts their data with
`tar --hard-dereference`, then runs `ldconfig` and `update-ca-certificates`
by hand. dpkg cannot unpack on Android: it creates backup hardlinks and
`link()` is denied inside app data. `github_access.dart` marks this as a
`shortcut:`; a prebuilt rootfs is the upgrade if apt is ever needed for more
than git and gh.

### The proxy

`GitHubProxy` starts two loopback listeners in one service and lives exactly as
long as the harness that needs it:

```
git ── http://127.0.0.1:PORT/github/... ──► https://github.com/...
gh  ── https://127.0.0.1:PORT/api/...   ──► https://api.github.com/...
```

- One random 24-byte launch token authenticates both. It is worthless outside
  loopback.
- The guest's `/root/.gitconfig` rewrites `https://github.com/` and
  `git@github.com:` to the HTTP listener and sends the launch token as an
  `extraHeader`.
- `GH_HOST=127.0.0.1:<port>`, `GH_ENTERPRISE_TOKEN=<launch token>` and
  `SSL_CERT_FILE=/root/.pocket/gh-cert.pem` are added to Pi's environment. gh
  treats the host as an enterprise instance; the certificate is public, the key
  stays in the app.
- The API listener maps `/api/v3/<rest>` and `/api/<rest>` to
  `api.github.com/<rest>`, `/api/graphql` and `/api/v3/graphql` to the
  GraphQL endpoint, `/api/uploads/...` to `uploads.github.com`, and anything
  else to git smart HTTP. Git uses `Basic base64("x-access-token:" + token)`;
  API calls use `token <token>`.
- On a 401 the proxy refreshes the token from Nango once and retries replayable
  requests. Other socket and timeout failures retry once after a short delay.
- The real token is cached in app memory only and dropped with the proxy.

One account in v1: the proxy uses the first `github` connection. All repositories
that the Nango GitHub app can reach are available to the agent, because that is
the scope of the authorization, not a setting.

## The Connectors UI

- **First run:** one field for the Nango key, **Advanced** for a self-hosted URL,
  and **Save and continue**. Nothing is stored until Nango accepts the key.
- **Catalog:** search across roughly 1,600 providers, a **Works out of the box**
  filter, **Connect** per row, and **Load more** paging.
- **Connected:** one row per connection (integration name and the account label
  from its tags, or "connected"; tapping opens the connection id), then
  **Git & gh access** when GitHub is connected, then the catalog entry.
- **Connector settings** (the cog): the masked key (`••••••••` plus the last
  four), a field for a replacement key, the base URL, **Save**, and
  **Remove the Nango key**.

No secret reaches the guest at any point: not the Nango key, not a session token
in `mcp.json`, not the GitHub token. The guest holds loopback URLs, a launch
token and a public certificate.

## Troubleshooting

### A server is in `mcp.json` but the model does not use it

Work through the chain in order, because each link fails silently:

1. **Process.** Pi reads `mcp.json` at startup. If the file was written without a
   restart, the toolset is the old one. Change a connector setting to force a
   sync, or restart the app; `_syncMcp` restarts only when the file changed.
2. **Proxy.** The URL must be `http://127.0.0.1:<port>`. If the app restarted
   since the write, the old ports are dead. Every `write()` stops the previous
   proxies first, so a failed re-mint can leave a stale file pointing at nothing.
3. **Session expiry.** Sessions are short-lived. `refreshIfNeeded()` covers the
   five minutes before expiry, but a session that expired while the app was
   asleep is only fixed by a fresh write.
4. **Reachability.** A server that failed the probe is omitted from the file
   entirely (`agent mcp: <name> is not reachable at …`). Check the URL host and
   Nango status, not the tool name.
5. **Codemode.** The server is listed under `mcp_servers`; the tools are reached
   through `searchTools`/`describeTool`. Asking the model to "use the GitHub
   tool" without a script proves nothing.

Debug output comes from `debugPrint` with the prefix `agent mcp:` and
`mcp proxy:`. There is no UI signal for an expired session; the tools simply go
quiet.

### Reconnect to mint a new session

Reconnecting is the reliable reset. Open **Catalog**, connect the same app again,
and Nango returns a fresh connection. The app mints its session on the next
`AgentMcp.write()`: force one by re-saving the Nango key (or restart the app),
and Chat restarts once when the file changed. A new connection can also leave
the old one in place, in which case both appear as `github` and `github-2`. If
you only need a new session token, re-saving the key is enough.

### git or gh is missing inside the guest

- Check the switch is on; it is disabled without a `github` connection.
- `GitHubAccess.installed` needs both `/usr/bin/git` and `/usr/bin/gh`. A
  runtime reinstall wipes the rootfs, and the background warm-up has to install
  again.
- If enabling failed at `verifyToken`, the Nango key cannot read the GitHub
  token; the message says so rather than leaving a proxy that cannot work.

## Known gaps

- **No egress policy.** The proxies protect credentials, not the network. The
  guest can still reach the internet directly, so a prompt-injected model can
  exfiltrate whatever it can read. The proxy is where a policy would live; none
  is enforced.
- **Read-only by convention.** Nothing stops a connector tool from writing. The
  ranking prefers reads and pushes destructive tools to the bottom, but every
  integration pins all of its tools, and a pinned write tool executes when
  called. The read-only promise is a rule for the agent, not a boundary in the
  app.
- **Approval checks the server, not the tool.** Every connector call runs through
  the approval gate, but a server listed in the guest's `mcp.json` is allowed
  for all origins, while an unlisted server asks on a task and blocks elsewhere.
  A listed write tool therefore still executes when called; the read-only
  promise remains a rule for the agent, not a boundary in the app.
- **Tool choice is uncurated.** `rankTools` is a keyword-scored ordering
  heuristic over every tool an integration exposes; it does not filter or curate
  the set.
- **One GitHub account for git/gh.** Multiple connections become multiple MCP
  servers, but the git proxy maps one host and token pair to the first.
- **No expiry signal in the UI.** A session that expires mid-conversation looks
  like a model that forgot its tools.
- **Nango is a dependency.** No key or no network means no connectors; the write
  logs and returns rather than blocking Chat. With no key (client null) or no
  connections/servers it deletes any previous `mcp.json` (setting `changed` when
  it removed one); only an exception caught by the outer handler leaves the
  previous file in place, and `write()` has already stopped its proxies by then.
