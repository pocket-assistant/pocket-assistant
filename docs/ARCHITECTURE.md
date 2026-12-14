# Architecture

Decisions taken and the questions still open. If it is not in this file, it is not
decided — and the "not decided" list is the reason nothing here overstates itself.

## Platform

| Decision | Value | Why |
|---|---|---|
| Framework | Flutter (Dart), single codebase | One UI for both platforms; platform channels stay available for whatever the agent needs |
| Bundle / application id | `app.pocketassistant` on both platforms | One identifier to reason about; no legacy id to upgrade over |
| Device families | One universal iOS app covering iPhone and iPad | iPadOS is a distinct OS and a distinct product target, but one binary and one store listing |
| Minimum versions | Android 17 (API 37), iOS/iPadOS 26 | Only modern devices are in scope; no compatibility branches for older releases |
| iOS builds | Out of scope for now, project kept in-tree | Enabling it should be a build, not a migration |

## The runtime

The agent runs **on the phone**, in a Linux userland, with **no virtual machine**.

| Piece | What it is | Why |
|---|---|---|
| PRoot | ptrace-based path translator, termux build | No hypervisor, no KVM, no user namespaces — which is why it runs on a stock Samsung phone where an AVF guest cannot |
| Rootfs | `ubuntu-base 24.04.3` (glibc) | Pi is linked against `/lib/ld-linux-aarch64.so.1`. Alpine is musl, so Pi does not start there at all. A fact about the artefact, not a taste |
| Pi | single-file Bun executable, bundled per release | A first-run download depends on a URL that can move, on a device that should work offline |
| Checksums | `runtime/pins.json` | Verified at fetch time *and* install time. A runtime built from a swapped binary is worse than one that refused to build |

`ProotRuntime` builds the argv (`-0`, `-r rootfs`, `-b /dev /proc /sys`, `-w /root`),
`RuntimeLayout` owns where each artefact lives and what counts as ready, and
`isReady` is the only place allowed to decide whether the app may claim an agent.

## The agent boundary

`AgentHarness` is the only seam between the app and Pi: status label, text deltas,
settled, failed. `RpcHarness` speaks Pi's RPC mode (JSONL on stdin/stdout, `prompt`
in, `message_update` / `agent_settled` out) and ignores every record it does not
need — a client that renders every event starts rendering tool calls, and Chat is
not allowed to show those.

## The screens

- **Home** is agent-composed: an A2UI v1.0 surface rendered with the Pocket catalog
  (semantic components mapped to `Pd`). The agent writes it through `render_home`;
  the app pins the surface/catalog, bounds the file and routes actions to Chat.
- **Chat** is one persistent session: a status line while it works, then the final
  answer. No tool cards, ever. Home actions become visible user turns here.
- **Tasks** is shared: the agent files tasks and the user starts, stops and keeps the
  list clean. Task subagents have read-only tools plus `bash`/`edit`/`write`
  behind the approval gate; a waiting task is answered on the approval card.
- **Proactivity** is the dial for the foreground loop: level, city, calendar
  permission, last run, Run now.
- **Drawer** is the user's authority: Memory, Skills, Proactivity, Schedules,
  Connectors, Settings, About. None of it is agent-driven.

## The approval gate (decided, built)

Consequential tool calls are checked app-side before they run. The guest loads
`pocket-gate.ts` from the harness build and reads the per-build `POCKET_GATE_FILE`;
its Pi `tool_call` hook posts each call to the app's loopback `ApprovalGate`
server and awaits `{decision, reason, remember}`. Local rules answer obvious
cases; for the rest the app calls the main model as a tool-less reviewer
(`safe` allows, `unsafe` blocks with a reason, `unsure` or failure falls through
to the human). Only task origins can park for approval; Chat, proactive and
review are read-only and consequential calls are blocked with a reason to file a
task. A parked task waits indefinitely on an app-owned card above the Chat
composer (`Allow` or scoped `Always allow`, no Deny button; stop the task from
Tasks), with a high-importance notification when the app is in the background.

Why app-side matters: the decision is made and recorded outside the guest, and
the loopback gate token is a capability, not a credential. The gate is a safety
rail, not a sandbox: the hook is guest code and the rootfs remains the boundary
(see the runtime and security sections). Slice 7 hardening (pinning extensions,
tuning rules and the reviewer prompt) remains open; details in
`docs/APPROVALS.md`.

## Credential handling (decided, built)

The provider key stays in the Android Keystore. Pi is given a placeholder and pointed
at a loopback proxy the app runs; the real `Authorization` header is added as the
request leaves. PRoot leaves the guest on the phone's network stack, so `127.0.0.1`
is reachable from inside the rootfs — that is what makes this work without a socket
bridge.

The open half: the guest still has *general* network access. The proxy protects the
credential, not the egress. A prompt-injected model can still reach the internet with
whatever it can read in `/workspace`; the proxy gives us the place to enforce a policy
(allowlist, DLP, budgets) but no policy is enforced yet.

## Codemode

`codemode.mode` is **`only`**, written into the guest's `settings.json` on every
launch (`PiConfig.ensureCodemodeOnly`). Every tool the model uses is reached through
a codemode script — `tools.bash(...)`, `tools.read(...)` — and no tool is declared to
the model directly.

That is one surface instead of two, which matters for two reasons:

1. The model cannot sidestep the script lane, so there is exactly one place a call
   can be observed.
2. The approval gate sees every tool call through Pi's `tool_call` hook, including
   each nested call inside a codemode script.

The cost is that a script can make several calls and only the last one is visible in
the answer; the per-call records have to come from the hook, which is where the
gate sits.

## Connectors (decided, built, one limit)

Nango holds the authorizations; the app holds the Nango API key and mints one agent
session per connected integration, with that integration's tools pinned and the
search/execute meta tools off. The result is written to `~/.pi/agent/mcp.json` as a
server named after the integration, so the model calls `mcp__github__list_issues`.

Four things learned against the running API, each of which cost a round trip:

- `setup.type` in the catalogue is `nango-managed-app`, `none`, or `required`. Only
  the first can be created without your own OAuth app, and creating it needs
  `credentials: {"type":"NANGO_MANAGED"}`, which providers without a managed app
  reject outright.
- Connect sessions require `end_user`, even though the schema marks it deprecated.
- Agent sessions require tenant `tags` and reject `end_user_id` in the same place.
- MCP servers must be exposed as `codemode`, not `direct`: `codemode.mode: only`
  hides declared tools, so `direct` made the tools invisible twice over.

**Known limit: the session token expires and Pi reads `mcp.json` once per process.**
A long-running Chat session will outlive its tokens and the tools go quiet with no UI
signal. The fixes are to restart the Pi process when a session nears expiry, or to
re-mint per turn and accept a Pi restart. Neither is built.

Also uncurated: tools are pinned alphabetically up to 25 per integration. That is a
guess, not a selection.


## Memory and skills (built)

Memory is app-owned: a JSON store in app support, rendered into
`~/.pi/agent/AGENTS.md` at every harness build. The agent writes through one
small Pi extension, `pocket-memory.ts`, which appends a line to
`/workspace/.pocket/memory-inbox.jsonl`; Chat drains that inbox at turn
boundaries, validates it, and stamps source and date. The guest can edit the
generated file mid-session, but the app overwrites it on the next build, so the
canonical list never lives in the rootfs.

Skills are native Pi skills: one directory with `SKILL.md` per enabled skill
under `~/.pi/agent/skills/pocket/`. The app bundles a small catalogue, stores
custom skills in app support, and copies only the enabled set into the guest.
Pi advertises name and description and loads the body on demand; the app does no
routing.

Both are read by Pi once per process. `ChatScreen` includes the two store
revisions in its harness signature, so a change restarts Pi before the next turn.
The injected memory is capped at 80 facts or 4,000 characters; the UI can hold
more.

## Not decided

1. **Packaging the runtime in the APK.** Bundled assets versus first-run extraction;
   affects install size and first-launch time.
2. **The Pipedream token service.** Which host, and what authenticates the app to it.
3. **Background execution.** Android wants a foreground service with a visible
   notification; iOS has no equivalent. An always-on promise cannot be the same promise
   on both platforms.

## Absent on purpose

State management beyond `ChangeNotifier`, routing beyond a three-tab index, DI,
localisation, dark mode, and any platform channel. Each is a decision, and the runtime
above constrains all of them.
