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
| Checksums | `runtime/pins.json` | Verified at fetch time. The app does not re-check the payload on install yet, despite the wording in `pins.json`. A runtime built from a swapped binary is worse than one that refused to build |

`ProotRuntime` builds the argv (`-0`, `-r rootfs`, `-b /dev /proc /sys`, `-b <workspace>:/workspace`, `-w /workspace`),
`RuntimeLayout` owns where each artefact lives and what counts as ready, and
`isReady` is the only place allowed to decide whether the app may claim an agent.

Packaging is built both ways: a local build can bundle the payload in the APK,
while release builds ship `assets/runtime.json` and download the tarball
(`tool/runtime_archive.sh`, `RuntimeInstaller`). Background execution is built on
Android through `ProactiveWorker` and `ImprovementWorker` (WorkManager with the
cached Flutter engine), with due checks in `lib/background/` and `AgentService`
for the foreground-sharing case; iOS has no equivalent and is not built.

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
  answer. No tool cards, ever. Home actions become visible user turns here. Chat is
  read-only: consequential calls are blocked with a reason to file a task through
  `create_task`, and the app-owned approval card sits above the Chat composer for
  a waiting task's call.
- **Tasks** is shared: the agent files and the user can file; workers run up to two
  at a time and the rest queue; a finished task is reviewed and posted. Task
  subagents have read-only tools plus `bash`, `edit` and `write` behind the
  approval gate, and a waiting task is answered on the card. The user can start,
  clear finished, cancel, delete and retask, and the agent has the same lifecycle
  tools through the command drain.
- **Proactivity** is the dial for the loop: enabled, interval, per-weekday off
  hours, city, units, calendar permission, last outcome, Run now. It runs on its
  own read-only session and can run while Chat is open; the gate blocks
  consequential calls, and `create_task` is the only dispatch tool it may use.
- **Drawer** is the user's authority: Memory, Skills, Proactivity, Connectors,
  Settings (including Providers and Permissions). None of it is agent-driven.

## The approval gate (decided, built)

Consequential tool calls are checked app-side before they run. The guest loads
`pocket-gate.ts` from the harness build and reads the per-session
`workspace/.pocket/gate-<token>.json` through `POCKET_GATE_FILE`; its Pi
`tool_call` hook posts each call to the app's loopback `ApprovalGate` server
and awaits `{decision, reason, remember}`. The gate is fail-closed: a missing
or failed gate blocks. Local rules answer obvious cases; for the rest the app
calls the main model as a tool-less reviewer (`safe` auto-allows the ask-level
call, `unsafe` blocks with a reason, `unsure` or failure parks the call for
the human). Only task origins can park for approval; Chat, proactive, review and
improvement are read-only, and consequential calls are blocked with a reason to
file a task. The bash gate is a best-effort pattern match, not a shell parser:
risky patterns and redirections/`tee` outside `/workspace` ask, but scripts and
encodings can slip past (as can non-redirection writers such as `cp`/`mv`/`dd`,
`~`/`$VAR` expansions and `cd`). MCP tools are checked by
`mcp__<server>__<tool>` with the legacy `server__tool` form still accepted; both
improvement tools are safe. A connector server listed in `mcp.json` is allowed
for every origin, so a connector write tool crosses the read-only-by-origin
rule — an open limit until MCP tools are classified per read and write.

A parked task waits indefinitely on an app-owned card above the Chat composer
(`Allow` for one call, `Always allow` for a scoped rule revocable in
Settings → Permissions, `Deny` to refuse that single call while the task
continues; stopping the task from Tasks still aborts it), with a high-importance
notification when the app is in the background.

Why app-side matters: the decision is made and recorded outside the guest, and
the loopback gate token is a per-session capability, not a credential. The gate
is a safety rail, not a sandbox: the hook is guest code and the rootfs remains
the boundary (see the runtime and security sections). Slices 1–6 are built;
slice 7 hardening (pinning extensions, tuning rules and the reviewer prompt)
remains open. None of the gate's device paths has run on the S26 yet; the list
is in `docs/APPROVALS.md`.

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

**Session expiry.** Chat re-mints the Nango sessions with a five-minute margin and
restarts Pi when `mcp.json` changes, so a foreground session no longer outlives its
tokens. The gap that remains is the warm background workers: each reads `mcp.json`
once at process start, so after the sessions expire a worker can lose its MCP tools
until it is rebuilt or the app restarts.

Tool selection is no longer a guess: every tool an integration exposes is pinned,
ranked so the most relevant come first, with no 25-tool cap.


## Memory and skills (built)

Memory is app-owned: a JSON store in app support, rendered into
`~/.pi/agent/AGENTS.md` at every harness build. The generated file always starts
with the app's operating rules (`agentRules` in `pi_context.dart`) and appends
memory only when "Remember across chats" is on; a user's own `AGENTS.md` without
the app marker is left alone. The agent writes through one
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

1. **The Pipedream token service.** Which host, and what authenticates the app to it.
2. **Video analysis.** Scoped in `docs/VIDEO.md`: an app-side analyst behind a
   loopback tool, not a Pi provider path. It needs a platform API key, because the
   ChatGPT plan flow rejects video input.

## Absent on purpose

State management beyond `ChangeNotifier`, routing beyond a three-tab stack, DI,
localisation and dark mode. Native Kotlin is kept to a few narrow method channels
(runtime, update, developer tools/pairing, approvals, background work, and
permissions for notifications and calendar); there is no general plugin or bridge
layer. Each is a decision, and the runtime above constrains all of them.
