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
- **Tasks** is shared: the agent files and the user can file; read-only workers run
  up to two at a time and the rest queue; a finished task is reviewed and posted.
  The user can start, clear finished, cancel, delete and retask, and the agent has
  the same lifecycle tools through the command drain.
- **Proactivity** is the dial for the loop: enabled, interval, per-weekday off
  hours, city, units, calendar permission, last outcome, Run now. It runs on its
  own read-only session and can run while Chat is open.
- **Drawer** is the user's authority: Memory, Skills, Proactivity, Connectors,
  Settings. None of it is agent-driven.

## The approval gate (decided, not built)

Every tool call is audited **by an approval agent before it happens**, and that agent
is chosen by the user. Not a permission dialog: a model that reads the proposed call
and the context and decides. The gate sits between Pi's `tool_call` and execution,
which means it lives app-side — the guest proposes, the app decides.

Why app-side matters: the decision has to be makeable when the guest is compromised,
and it has to be visible in a transcript the guest cannot edit. Until it exists, the
rootfs is the only boundary and tools run unattended (see the runtime section).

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
2. The approval gate has a single interception point per call: the codemode bridge,
   not Pi's `tool_call` event plus every declared tool beside it.

The cost is that a script can make several calls and only the last one is visible in
the answer; the per-call records have to come from the bridge, which is where the
gate will sit anyway.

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

1. **Where approvals appear.** Chat is status-then-answer, so a gate that needs a
   decision has nowhere to live yet. Options: modal interruption, a card above the
   composer, or gating through Home's `question` card only. This blocks Chat's next
   step.
2. **Packaging the runtime in the APK.** Bundled assets versus first-run extraction;
   affects install size and first-launch time.
3. **The Pipedream token service.** Which host, and what authenticates the app to it.
4. **Background execution.** Android wants a foreground service with a visible
   notification; iOS has no equivalent. An always-on promise cannot be the same promise
   on both platforms.
5. **Video analysis.** Scoped in `docs/VIDEO.md`: an app-side analyst behind a
   loopback tool, not a Pi provider path. It needs a platform API key, because the
   ChatGPT plan flow rejects video input.

## Absent on purpose

State management beyond `ChangeNotifier`, routing beyond a three-tab stack, DI,
localisation and dark mode. Native Kotlin is kept to a few narrow method channels
(runtime, update, developer tools/pairing, background work, permissions); there is
no general plugin or bridge layer. Each is a decision, and the runtime above
constrains all of them.
