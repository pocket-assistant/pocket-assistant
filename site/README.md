# Pocket Assistant

An agent that lives on your phone. Android today; the iOS project is in-tree
but not built.

Pi runs **on the device** inside a PRoot Ubuntu rootfs, reached over Pi's RPC
mode. No virtual machine, no server, no network round trip to a box you own:
the phone is the computer.

```
Flutter app ── RpcHarness ──stdin/stdout JSONL──> PRoot ──> Pi ──> provider
      │                                            │
      │                                            └── /workspace  (host bind mount)
      ├── ProviderProxy  127.0.0.1:port  ── the provider key lives here, not in the guest
      ├── GitHubProxy    127.0.0.1:port  ── only when git/gh access is on
      ├── McpProxy       127.0.0.1:port  ── Nango MCP sessions, token held by the app
      └── ApprovalGate   127.0.0.1:port  ── guest gate hook; task calls can park for approval
```

## What it does

- **Home** is an A2UI v1.0 surface the agent composes. The app supplies the
  Pocket catalog, the design tokens, the screenshot preview and the action
  bridge; every card is the agent's.
- **Chat** is one persistent session: a status line while the agent works, then
  the final answer. It is read-only and dispatches work as tasks; tool calls
  never render there.
- **Proactive Chief** reads the time, the device calendar, weather and memory,
  decides whether anything is worth showing, and updates Home. It is read-only
  and can dispatch a task with `create_task`.
- **Approvals** appear as a card above the Chat composer for consequential task
  calls. Local rules and a tool-less reviewer model handle obvious cases; an
  unsure call asks with **Allow** and **Always allow** (scoped tool + command/
  path rule, revocable in Settings → Permissions). Chat, proactive and review
  calls are blocked with a reason to file a task.
- **Memory and Skills** are app-owned stores; the guest receives generated
  `AGENTS.md` and `SKILL.md` files.
- **Connectors** expose Nango integrations as MCP servers behind loopback
  proxies, and optionally git/gh through the app proxy.
- **Updates** come from GitHub Releases with a checksum and the system installer.

## Start here

| If you want to… | Read |
|---|---|
| Understand the moving parts | [Harness, runtime and security](harness.md) |
| Work on Home or the A2UI catalog | [Home and A2UI](home.md) |
| Change the proactive loop | [Proactive Chief](proactive.md) |
| Add a connector or debug MCP | [Connectors and MCP](connectors.md) |
| Cut a release | [Releases and updates](releases.md) |
| Build, test or add a component | [Development and testing](development.md) |
| Fix a device problem | [Troubleshooting](troubleshooting.md) |
| Teach the agent about its own environment | [Agent guide](agent.md) |

## Status

Open beta. Android 17 (API 37), arm64 only. Chat and proactive runs are
read-only; consequential work runs in a task subagent and asks through the
approval card above Chat (with a high-importance notification when the app is in
the background). Always-allow rules are scoped and revocable in Settings →
Permissions. The runtime is a downloaded, checksum-pinned payload; it is not
committed.