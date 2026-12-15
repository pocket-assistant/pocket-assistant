# Audit and approvals

Scope for logging every CodeMode call, checking code calls for safety, asking
the user when a check is unsure, and notifying the phone when a call is waiting.
Slices 1–6 are implemented: the audit log, the approval gate with local rules,
the main-model reviewer, the Chat card and `waiting` task state, the
high-importance notification, and the Settings → Permissions list. Slice 7
(hardening) remains open.

## Decisions

1. **Gate scope:** consequential calls only. Reads inside `/workspace` and
   harmless navigation stay free.
2. **Card:** above the Chat composer, in Chat.
3. **Waiting:** no software timeout. Consequential calls may only run in a
   background task; Chat and proactive must file a task instead, and review and
   improvement have no dispatch tool and stay read-only. The reviewer has no
   tools; it gets the code and the prompt and judges safety.
4. **Buttons:** `Allow`, `Always allow` and `Deny`. `Allow` answers one call.
   `Always allow` persists a scoped rule (tool + exact command/path, or
   tool-wide when there is no target) in `permissions.json`, shown and revoked
   in Settings → Permissions; the reviewer is skipped next time. `Deny` refuses
   that single call — the gate blocks with "The user denied this call." — and the
   task keeps running. Stopping a waiting task from Tasks still aborts the whole
   task and clears its card.
5. **Reviewer model:** the main model.
6. **Audit retention:** bounded now, export later.
7. **`models.*` gate:** include the coarse script scan in slice 2.
8. **Consent is the card.** Free text is never approval: "yes", "go ahead" or
   "do it" in Chat does not authorize a consequential call. Only the approval
   card does, and the card is model-opaque — the agent cannot read, summarize
   or predict its contents, so it must not claim the user approved.

This follows OpenCode's permission shape: per-tool rules with allow/ask/deny,
a one-off allow, an always-allow rule, and a deny. The difference is that a
phone turn must not sit blocked on a human, so the work moves to a task.

## What Pi already gives us

Verified against the bundled Pi 1.8.0 in the runtime payload, not assumed:

- Every turn emits `tool_execution_start {toolCallId, toolName, args}` and
  `tool_execution_end {result, isError, durationMs}`.
- The outer call is `codemode` and `args.code` is the **whole script**.
- Each `tools.x()` inside the script emits its own nested start/end with
  `parentToolCallId` set to the outer id. Args, results, status and duration are
  included.
- The codemode result also carries `details.calls[]` with name, args preview,
  status, duration and error.
- `RpcHarness` records the tool start/end pair for every call into `CallAudit`
  (built, `lib/agent/rpc_harness.dart`). No guest change was needed for the
  audit.
- A Pi extension can register `pi.on("tool_call", ...)` and return
  `{block: true, reason}`. The hook is awaited before the tool runs, for nested
  codemode calls as well. A block becomes an ordinary error tool result.
- `ctx.ui.confirm(...)` inside a hook emits `extension_ui_request` and awaits
  `extension_ui_response`. This can pause a turn for a human without a resume
  protocol, but it blocks the guest's event loop; the HTTP variant below avoids
  that risk.
- Codemode's `searchTools` / `describeTool` are sandbox globals, not tool calls,
  so they cannot be hooked. `models.classify` / `models.generateImages` are the
  same: they reach the provider through the app's credential proxy and only show
  up inside `details.calls`. The only gate for those is the outer codemode call.

The app is on Pi's tool-call path through `pocket-gate.ts`, a guest extension
that registers `pi.on("tool_call", ...)` and asks the app over loopback. The
app still does not watch `tool_execution_start` for enforcement: the event is
emitted before the hook and cannot stop anything, and there is no reply channel
for tools from that event. Watching it remains useful only for the audit.

## Audit log

**Where (built):** a `CallAudit` sink in the app, fed by `RpcHarness` for
every harness build. One choke point covers Chat, proactive, task, review and
improvement turns. The guest never writes it and cannot edit it.

**What (built):** `calls.jsonl` in the app's workspace support directory, one
record per finished call:

```json
{
  "ts": "2026-12-13T21:04:11.203Z",
  "session": "pocket",
  "origin": "chat|proactive|task:t-…|review|improvement",
  "turn": "prompt-id",
  "call": "<outer>/1",
  "parent": "<outer>",
  "tool": "bash",
  "args": "…",
  "code": "…",
  "status": "ok|error",
  "durationMs": 812,
  "result": "…"
}
```

- `args`, `code` and `result` are capped at 4096, 8192 and 4096 characters
  with a truncation marker; the caps live in `CallAudit`.
- The outer codemode record holds the script; nested records hold the individual
  tools. Joining on `parent` reconstructs a script's whole effect.
- Text is redacted with `redactReport` (`lib/util/redact.dart`, the same helper
  as the bug-report queue) before writing.
- `RpcHarness` takes `sessionId`, `origin`, `freshSession` and `audit`;
  `buildHarness` passes them. The warm worker updates `sessionId` and `origin`
  per run, so the fields are read when a row is written.
- Retention: built as 1 MB rotation across two files (`calls.jsonl` and
  `calls.1.jsonl`), not a daily or line-count ring. A Developer Tools tail is
  built (`DeveloperAdbScreen` reads `CallAudit.tail` every 5 s); export/share
  is not built.
- The gate does not add `decision` or `policy` fields or `blocked`/`waiting`
  statuses to the record yet; the built record has `ok`/`error` only.

**Tests (built):** `test/rpc_harness_test.dart` feeds a fake process with
codemode start/end and nested calls and asserts the records;
`test/call_audit_test.dart` covers the caps, redaction, rotation and tail.

**Slice 1 (built):** audit only. No gate, no guest change; the Developer Tools
tail is the only UI. It remains the evidence for tuning the approval rules and
their false positives.

## Approval gate

**Mechanism (built):** a `pocket-gate.ts` extension, an app-side loopback
server (`ApprovalGate`), and a per-session
`workspace/.pocket/gate-<token>.json` config. The extensions themselves live in
the guest's `/root/.pi/agent/extensions/`; only the gate config sits in
`workspace/.pocket/`.

1. `buildHarness` opens a gate session, writes the per-session
   `workspace/.pocket/gate-<token>.json` (URL and capability token) and the
   extension, then passes the config path to the guest as `POCKET_GATE_FILE`.
   The token is per-session and is never logged or shared.
2. A `tool_call` hook in the guest posts `{token, call, parent, tool, args,
   code}` to `/check` and awaits the answer. There is no gate timeout; the
   wait is the user's.
3. The gate checks the token, then applies the rules. A matching `allow`
   answers immediately; a matching `deny` blocks; everything consequential is
   `ask`.
4. On `ask`, the gate runs the reviewer (below), then either answers (`safe`
   or `unsafe`) or parks the call as a pending approval.
5. The held HTTP response returns `{decision, reason, remember}`; the extension
   returns `{block: false}` or `{block: true, reason}`. The turn continues; it
   is never resumed, because it was never stopped.
6. The gate is **fail-closed**: a bad or missing referenced config, a failed
   gate request, malformed input, an unknown token or an app-side exception all
   block with `Approval gate unavailable.` (or a specific reason). Only a
   legacy runtime with no gate file configured at all is allowed, as before.

**Task-only enforcement:** the same hook runs in every session, and the app
supplies the origin with the session. Warm background workers carry the writer
toolset, but the gate enforces origin:

- Chat (`origin: chat`): Chat is read-only (no `bash`, `edit` or `write`).
  A consequential call is **blocked** with a reason that tells the model to
  file a task with `create_task`. Chat keeps the task-management dispatch
  tools, `report_bug` and `resolve_improvement`; it never shows a card
  mid-turn and never hangs.
- Proactive (`origin: proactive`): the same refusal, with the same "file a
  task" reason. `create_task` is in the proactive read-only allowlist
  (`proactiveToolNames` in `harness_factory.dart`); it is the only mutation
  allowed, and it only appends a command, like `post_to_chat` already does.
- Review (`origin: review`): read-only only; consequential calls are blocked
  the same way and never park for approval.
- Improvement (`origin: improvement`): read-only; `propose_improvement` is
  its one extra tool and is safe, never asking.
- Task (`origin: task:<id>`): read-only tools plus `bash`, `edit` and
  `write`; rules first, then the reviewer, then the card. This is the only
  origin where a consequential call can run.

**Rules (built, local, no model):**

- `write`/`edit` outside `/workspace` → ask.
- `bash` matching risky patterns (`rm`, `sudo`, `curl`/`wget` to a
  non-loopback host, `chmod 777`, or a pipe to `sh`/`bash`) → ask.
- `bash` redirections (`>`, `>>`, `2>`, `&>`) or `tee` to a path
  outside `/workspace` → ask (`bash-redirect-outside-workspace`).
- MCP servers not listed in the guest's `mcp.json` → ask on a task and block
  on non-task origins. Tool names are parsed as
  `mcp__<server>__<tool>`; the legacy `server__tool` form is still accepted.
  Listed servers are allowed for every origin (the connector exception below).
- Device writes (`input`, `install`, `push`) → ask unless the Developer Tools
  write switch is already on.
- Scripts containing `models.` → the outer call asks (the only way to cover
  `models.classify` / `generateImages`).
- `resolve_improvement` and `propose_improvement` are safe and never ask.
- Everything else inside `/workspace` → allow.

The bash gate is a **best-effort pattern match, not a shell parser**.
Redirections and `tee` to paths outside `/workspace` are caught now; scripts,
variables and encodings that hide a path or command are not. Treat the rules as
a safety rail and rely on the reviewer and the card for anything non-obvious.

**Reviewer (built):** no tools at all. The app calls the main model with the
codemode script, the nested call, the task goal and the triggering user text
(redacted), plus the rule that fired, and asks for `safe`, `unsafe` or
`unsure`. `goalFor` supplies only the task goal, and the gate currently
passes it as both `taskGoal` and `userText`. The reviewer is a plain provider
call from Dart, not a Pi turn, so it cannot act on the phone. **`safe`
auto-allows the ask-level call; `unsafe` blocks with the reason; `unsure` or
any failure parks the call for the card (fail closed to the human).** The
verdict is cached by origin plus canonical tool/args/code JSON, not a hash.
The call is app-side so the key never enters the guest.

**The wait:** unlimited by design. The parking request lives in
`ApprovalController` and the task is `TaskStatus.waiting`; the task turn's
10-minute cap and `RpcHarness`'s 15-minute timeout both suspend while an
approval is pending, so there is no software timeout. AgentService keeps the
process alive while the app is in the foreground; if Android kills the app, a
waiting task fails with `approval lost`, a task loaded in that state fails the
same way, the card is cleared, and a notification tap for the missing request
shows "expired". Stopping or cancelling a task clears its pending approvals and
aborts the turn. True survival across process death would need a resumable task
and is out of scope.

**Why not the alternatives:**

| Option | Problem |
| --- | --- |
| Watch `tool_execution_start` in Dart | Cannot stop the call; the event is before execution |
| `ctx.ui.confirm` dialog | Waits on stdin in the guest; plausible deadlock risk inside the codemode worker |
| Abort the turn and replay | The session already holds the tool call; no resume path exists |
| Guest writes an audit/decision file | Two writers, and a compromised guest can skip it |
| Block the Chat turn | The main thread hangs, which is the thing this design forbids |

**Failure modes handled:**

- App death kills Pi (child process). Pending cards are cleared, the waiting
  task fails with `approval lost`, and a tap on the stale notification shows
  expired.
- Multiple pending calls from `Promise.all`: `ApprovalController` queues them
  FIFO; the card shows one at a time with a count.
- A denied call is a normal tool error carrying "The user denied this call.";
  the task keeps running and the model sees the block reason.
- Harness restarts cancel pending approvals.
- `Always allow` writes a scoped rule (tool + command/path pattern), not a
  blanket. Rules live in app support `permissions.json` and are shown and
  revoked in Settings → Permissions.

## Card and notification

**Card (built):** an app-owned card above the Chat composer, fed by
`ApprovalController extends ChangeNotifier`. State per request: id, task id,
tool, args preview, script excerpt, reviewer reason, status, and the three
buttons.

- `Allow` answers this call only.
- `Always allow` answers and persists a scoped rule (tool + exact command/path,
  or tool-wide when there is no target) in app support `permissions.json`;
  later matching calls skip the reviewer and the card. The rule is shown and
  can be revoked in Settings → Permissions.
- `Deny` refuses that single call: the gate returns block "The user denied this
  call." and the task continues. To stop the whole waiting task instead, stop
  it from Tasks; stopping cancels pending approvals, clears the card, and aborts
  the turn.
- The card is not a Home `QuestionCard`: a Home action becomes a **new** Chat
  turn, and `Conversation.send` drops sends while busy, so it cannot answer a
  call blocking a task. A Home variant would need a special action like
  `dismiss_home`; leave it for later.
- Queue multiple requests; clear on answer, task stop, task end, and harness
  restart.

**Notification (built):** a `pocketassistant/approvals` channel,
`IMPORTANCE_HIGH`, posted from a small Kotlin channel (`notify({id, title,
body})`) and an app-side `ApprovalPlatform`. The `PendingIntent` carries
`EXTRA_APPROVAL=<id>` and reuses the `pair=1` pattern: read it in
`configureFlutterEngine` for a cold start and in `onNewIntent` for a warm tap,
then forward it to Dart. Tapping opens Shell → Chat, focused on the card; if the
request is gone, the screen says it expired.

Background runs: a task waiting for approval is exactly the case for the
notification. Proactive runs must file a task, so the notification comes from
that task, not from the proactive turn.

## Trust boundary

The hook is guest code. `PiContextWriter` rewrites extensions on every build, so
tampering is repaired at the next launch — but extension pinning is still slice
7, and this is not a hard boundary. The only hard boundaries remain the
app-side proxies (credentials, MCP, GitHub, pocketd). State this honestly in the
UI: the gate is a safety rail, not a sandbox.

Known bypasses: `models.*` inside codemode (covered only by the coarse script
scan), direct network from the guest outside a tool call, the outer codemode
call itself, and bash commands the best-effort pattern match does not see:
non-redirection writers (`cp`, `mv`, `ln`, `dd`, `sed -i`, `install`), `~` and
`$VAR` expansions, `cd` followed by a relative path, heredocs, env prefixes
(`FOO=x tee`), `xargs tee` and `busybox tee`. `searchTools` / `describeTool` are
read-only and harmless.

**Open limit: connector tools cross the read-only boundary.** The policy allows
any MCP tool whose server is in the guest's `mcp.json` for every origin, so a
listed connector's write tool (for example a GitHub create or comment tool) can
be called from Chat without a card; only built-in writes (`bash`, `edit`,
`write`, device writes) are origin-blocked. Classifying MCP tools per read and
write, or moving connector calls behind tasks, is a follow-up; `site/connectors.md`
states the same gap.

## Not yet verified on device

The gate has unit and widget tests but none of these paths has run on the S26
yet: `pocket-gate.ts` under PRoot (including nested `tools.*` calls in a codemode
script tripping the hook), the high-importance notification post and tap (cold
and warm `EXTRA_APPROVAL`), the card and `Waiting` task UI with the Stop action,
Settings → Permissions, and the reviewer's real latency for a flagged call.

## Slices

1. **Audit — built.** `CallAudit`, `RpcHarness` capture, redaction/caps,
   rotation, Developer Tools tail, tests. No guest change.
2. **Rules + task-only gate — built.** `ApprovalGate` loopback server,
   per-session `gate-<token>.json` + `POCKET_GATE_FILE`, `pocket-gate.ts`,
   conservative rules (including redirects/tee outside `/workspace` and MCP
   naming), `models.` script scan, Chat/proactive/review refusal that tells
   the model to file a task, `create_task` in the proactive allowlist; safe
   improvement tools.
3. **Reviewer — built.** App-side main-model provider call with the script,
   call, goal and prompt (the goal is also passed as the user text); no tools;
   `safe` allows the ask-level call, `unsafe` blocks, `unsure` or failure
   parks the card; cache keyed by origin plus canonical call JSON. Rules still
   answer the obvious cases.
4. **Card + wait — built.** `ApprovalController` FIFO queue,
   `TaskStatus.waiting`, task/RPC timeout suspension, Chat card with `Allow` /
   `Always allow` / `Deny`, cleanup on stop/end/restart.
5. **Notification — built.** `pocketassistant/approvals` channel,
   high-importance notification, `EXTRA_APPROVAL` intent to Chat, expired
   state.
6. **Always-allow rules UI — built.** Settings → Permissions list, scoped
   tool + command/path rules in `permissions.json`, revoke.
7. **Hardening — not built.** Pin extensions, review rule false positives from
   the audit, tune the reviewer prompt; the bash gate remains best-effort.

No new Dart dependencies in any slice.

## Resolved during implementation

- **Deny.** The card has `Deny` beside `Allow` and `Always allow`; it refuses
  that one call and the task continues. Stopping the task from Tasks remains the
  way to abort the whole waiting task.
- **`Always allow` granularity.** Tool + exact command/path (tool-wide when
  there is no target), stored in app support `permissions.json` and
  shown/revoked in Settings → Permissions.
- **App death while waiting.** Accepted: the task fails with `approval lost`,
  the card clears, and a stale notification tap shows expired. A resumable task
  is out of scope.

## Not doing

- No app-side "watch and block" — it cannot block.
- No abort-and-replay approval.
- No guest-held token beyond the loopback capability token.
- No automatic approval for MCP or device writes without the user's existing
  switch.
- No resumable task across app death in this scope.
