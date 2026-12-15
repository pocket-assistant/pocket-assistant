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
      └── pocketd        127.0.0.1:port  ── token-gated, audited device API for the guest and a desktop agent
```

## What it does

- **Home** is an A2UI v1.0 surface the agent composes. The app supplies the
  Pocket catalog, the design tokens, the screenshot preview and the action
  bridge; every card is the agent's.
- **Chat** is one persistent session: a status line while the agent works, then
  the final answer. Tool calls never render there. Chat is read-only and
  dispatches consequential work to Tasks.
- **Tasks** hold work the agent files for itself: workers run up to two at a
  time, queue the rest, and report back to the list. A task subagent can use
  `bash`, `edit` and `write` behind the approval card.
- **Approvals** are app-side: policy rules, a tool-less reviewer, a card above
  Chat (Allow, Always allow, Deny) and remembered rules revocable in Settings →
  Permissions.
- **Proactive Chief** reads the time, the device calendar, weather and memory,
  decides whether anything is worth showing, and updates Home. It is read-only
  and may only file tasks with `create_task`.
- **Improvement** watches a bounded digest of recent Chat, tasks, memories and
  custom skills on a 24-hour idle schedule and after Chat turns whose digest
  signals a memory request or correction (it keeps the newest 50 proposals),
  proposes memory or skill changes, auto-applies low-risk memory additions and
  updates, and stages removals and skill changes for approval in Chat.
- **Developer Tools** add a device bridge over the pocketd API: adb, shell
  queries, screenshots and perfetto traces, off until enabled in Settings.
- **Memory and Skills** are app-owned stores; the guest receives generated
  `AGENTS.md` and `SKILL.md` files.
- **Connectors** expose Nango integrations as MCP servers behind loopback
  proxies, and optionally git/gh through the app proxy.
- **Updates** come from GitHub Releases with a checksum and the system installer.

## Start here

| If you want to… | Read |
|---|---|
| Understand the moving parts | [Harness, runtime and security](harness.md) |
| Review the approval gate or remembered permissions | [Harness, runtime and security](harness.md) |
| Work on Home or the A2UI catalog | [Home and A2UI](home.md) |
| Change the proactive loop | [Proactive Chief](proactive.md) |
| Review improvement proposals or the idle loop | [Improvement](improvement.md) |
| Add a connector or debug MCP | [Connectors and MCP](connectors.md) |
| Cut a release | [Releases and updates](releases.md) |
| Build, test or add a component | [Development and testing](development.md) |
| Fix a device problem | [Troubleshooting](troubleshooting.md) |
| Teach the agent about its own environment | [Agent guide](agent.md) |

## Status

Open beta. Android 17 (API 37), arm64 only. Chat, proactive, review and
improvement are read-only; task subagents can run `bash`, `edit` and `write`
behind the app-side approval gate (reviewer, card above Chat, remembered rules
revocable in Settings → Permissions). Improvement auto-applies low-risk memory
additions and updates and stages memory removals and skill changes for approval
in Chat. The runtime is a downloaded, checksum-pinned payload; it is not
committed.