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
   background task; Chat and proactive must file a task instead, and review has
   no dispatch tool and stays read-only. The reviewer has no tools; it gets the
   code and the prompt and judges safety.
4. **Buttons:** `Allow` and `Always allow`. `Always allow` persists a scoped
   rule (tool + exact command/path, or tool-wide when there is no target) in
   `permissions.json`, shown and revoked
   in Settings → Permissions; the reviewer is skipped next time. There is no
   Deny button: a waiting task is stopped from Tasks, which clears its card.
5. **Reviewer model:** the main model.
6. **Audit retention:** bounded now, export later.
7. **`models.*` gate:** include the coarse script scan in slice 2.
8. **Consent is the card.** Free text is never approval: "yes", "go ahead" or
   "do it" in Chat does not authorize a consequential call. Only the approval
   card does, and the card is model-opaque — the agent cannot read, summarize
   or predict its contents, so it must not claim the user approved.

This follows OpenCode's permission shape: per-tool rules with allow/ask/deny,
a one-off allow, and an always-allow rule. The difference is that a phone turn
must not sit blocked on a human, so the work moves to a task.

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
- `RpcHarness` originally ignored all of it (`lib/agent/rpc_harness.dart:104-106`);
  the audit slice now captures it. No guest change was needed for the audit.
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

**Where:** a `CallAudit` sink in the app, fed by `RpcHarness` for every harness
build. One choke point covers Chat, proactive, task and review turns. The guest
never writes it and cannot edit it.

**What:** `calls.jsonl` in the app support directory, one record per event:

```json
{
  "ts": "2026-12-13T21:04:11.203Z",
  "session": "pocket",
  "origin": "chat|proactive|task:t-…|review",
  "turn": "prompt-id",
  "call": "<outer>/1",
  "parent": "<outer>",
  "tool": "bash",
  "args": "…",
  "code": "…",
  "status": "ok|error|blocked|waiting",
  "durationMs": 812,
  "result": "…",
  "decision": "allow|allow-always|ask|timeout|exit",
  "policy": "rule-id or reviewer verdict"
}
```

- `args` and `result` are capped (a few KB each, like `pocketd._cap`); `code` is
  capped too, with a marker when truncated.
- The outer codemode record holds the script; nested records hold the individual
  tools. Joining on `parent` reconstructs a script's whole effect.
- Redact the same key shapes as `report_queue.dart` before writing.
- Add `sessionId` and `origin` to the `RpcHarness` constructor; it already gets
  `sessionId` at `harness_factory.dart:284` and drops it.
- Retention: a bounded file (ring or daily rotate, e.g. 5,000 lines / 30 days).
  A Developer Tools tail is enough for v1; export/share is later.

**Tests:** `test/rpc_harness_test.dart` already drives a fake process with
arbitrary JSONL. Feed it a codemode start/end with nested calls and assert the
records; assert the cap and redaction.

**Slice 1:** shipped the audit alone — no gate, no UI, no guest change. It
remains the evidence for tuning the approval rules and their false positives.

## Approval gate

**Mechanism:** a `pocket-gate.ts` extension, an app-side loopback server
(`ApprovalGate`), and a per-build `workspace/.pocket/gate-<token>.json`
written next to the other extensions.

1. `buildHarness` writes the per-build `workspace/.pocket/gate-<token>.json`
   (URL and capability token) and the extension, then passes the config path to
   the guest as `POCKET_GATE_FILE`.
2. A `tool_call` hook in the guest posts `{token, call, parent, tool, args,
   code}` to `/check` and awaits the answer. There is no gate timeout; the
   wait is the user's.
3. The gate applies the rules. A matching `allow` answers immediately; a
   matching `deny` blocks; everything consequential is `ask`.
4. On `ask`, the gate runs the reviewer (below), then either answers or parks
   the call as a pending approval.
5. The held HTTP response returns `{decision, reason, remember}`; the extension
   returns `{block: false}` or `{block: true, reason}`. The turn continues; it
   is never resumed, because it was never stopped.

**Task-only enforcement:** the same hook runs in every session, and the app
supplies the origin with the session. Warm background workers carry the writer
toolset, but the gate enforces origin:

- Chat (`origin: chat`): Chat is read-only (no `bash`, `edit` or `write`).
  A consequential call is **blocked** with a reason that tells the model to
  file a task with `create_task`. Chat keeps the task-management dispatch
  tools and `report_bug`; it never shows a card mid-turn and never hangs.
- Proactive (`origin: proactive`): the same refusal, with the same "file a
  task" reason. `create_task` is in the proactive read-only allowlist
  (`readOnlyNames` in `harness_factory.dart`); it only appends a command, like
  `post_to_chat` already does.
- Review (`origin: review`): read-only only; consequential calls are blocked
  the same way and never park for approval.
- Task (`origin: task:<id>`): read-only tools plus `bash`, `edit` and
  `write`; rules first, then the reviewer, then the card. This is the only
  origin where a consequential call can run.

**Rules (local, no model):**

- `write`/`edit` outside `/workspace` → ask.
- `bash` matching risky patterns (`rm`, `sudo`, `curl`/`wget` to a
  non-loopback host, `chmod 777`, or a pipe to `sh`/`bash`) → ask.
- MCP servers not on the user's connector list → ask.
- Device writes (`input`, `install`, `push`) → ask unless the Developer Tools
  write switch is already on.
- Scripts containing `models.` → the outer call asks (the only way to cover
  `models.classify` / `generateImages`).
- Everything else inside `/workspace` → allow.

**Reviewer:** no tools at all. The app calls the main model with the codemode
script, the nested call, the task goal and the triggering user text (redacted),
plus the rule that fired, and asks for `safe`, `unsafe` or `unsure`. The
reviewer is a plain provider call from Dart, not a Pi turn, so it cannot act on
the phone. `safe` allows; `unsafe` blocks with the reason; `unsure` or any
failure parks the call for the card (fail closed to the human). Cache the
verdict per script hash for the task. The call is app-side so the key never
enters the guest.

**The wait:** unlimited by design. The parking request lives in
`ApprovalController` and the task is `TaskStatus.waiting`; the task turn's
10-minute cap and `RpcHarness`'s 15-minute timeout both suspend while an
approval is pending, so there is no software timeout. AgentService keeps the
process alive while the app is in the foreground; if Android kills the app, a
waiting task fails with `approval lost`, the card is cleared, and a notification
tap for the missing request shows "expired". Stopping or cancelling a task
clears its pending approvals and aborts the turn. True survival across process
death would need a resumable task and is out of scope.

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
- A denied call is a normal tool error; memoize the deny per script/task so the
  model does not loop.
- Harness restarts cancel pending approvals.
- `Always allow` writes a scoped rule (tool + command/path pattern), not a
  blanket. Rules live in app support `permissions.json` and are shown and
  revoked in Settings → Permissions.

## Card and notification

**Card:** an app-owned card above the Chat composer, fed by
`ApprovalController extends ChangeNotifier`. State per request: id, task id,
tool, args preview, script excerpt, reviewer reason, status, and the two
buttons.

- `Allow` answers this call only.
- `Always allow` answers and persists a scoped rule (tool + command/path
  command/path) in app support `permissions.json`; later matching calls skip the
  reviewer and the card. The rule is shown and can be revoked in
  Settings → Permissions.
- No deny button, per the decision. A task that is never approved stays
  `waiting`; stop it from Tasks. Stopping cancels pending approvals, clears the
  card, and aborts the turn.
- The card is not a Home `QuestionCard`: a Home action becomes a **new** Chat
  turn, and `Conversation.send` drops sends while busy, so it cannot answer a
  call blocking a task. A Home variant would need a special action like
  `dismiss_home`; leave it for later.
- Queue multiple requests; clear on answer, task stop, task end, and harness
  restart.

**Notification:** a `pocketassistant/approvals` channel, `IMPORTANCE_HIGH`, posted
from a small Kotlin channel (`notify({id, title, body})`). The `PendingIntent`
carries `EXTRA_APPROVAL=<id>` and reuses the `pair=1` pattern: read it in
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
scan), direct network from the guest outside a tool call, and the outer codemode
call itself. `searchTools` / `describeTool` are read-only and harmless.

## Slices

1. **Audit** — implemented: `CallAudit`, `RpcHarness` capture,
   redaction/caps, developer tail, tests. No guest change.
2. **Rules + task-only gate** — implemented: `ApprovalGate` loopback server,
   per-build `gate-<token>.json` + `POCKET_GATE_FILE`, `pocket-gate.ts`,
   conservative rules, `models.` script scan, Chat/proactive/review refusal
   that tells the model to file a task, `create_task` in the proactive
   allowlist.
3. **Reviewer** — implemented: app-side main-model provider call with the
   script, call, goal and prompt; no tools; `safe`/`unsafe`/`unsure`; fail
   closed to the card; per-task script-hash cache. Rules still answer the
   obvious cases.
4. **Card + wait** — implemented: `ApprovalController` FIFO queue,
   `TaskStatus.waiting`, task/RPC timeout suspension, Chat card with `Allow`
   / `Always allow`, cleanup on stop/end/restart.
5. **Notification** — implemented: `pocketassistant/approvals` channel,
   high-importance notification, `EXTRA_APPROVAL` intent to Chat, expired
   state.
6. **Always-allow rules UI** — implemented: Settings → Permissions list,
   scoped tool + command/path rules in `permissions.json`, revoke.
7. **Hardening** — remaining: pin extensions, review rule false positives from
   the audit, tune the reviewer prompt.

No new Dart dependencies in any slice.

## Resolved during implementation

- **No deny button.** A waiting task is refused by stopping it from Tasks;
  stopping cancels and clears pending cards and aborts the turn. `Allow` answers
  one call; `Always allow` adds a scoped rule.
- **`Always allow` granularity.** Tool + exact command/path (tool-wide when
  there is no target), stored in app
  support `permissions.json` and shown/revoked in Settings → Permissions.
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