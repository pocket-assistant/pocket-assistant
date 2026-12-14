# Audit and approvals

Scope for logging every CodeMode call, checking code calls for safety, asking
the user when a check is unsure, and notifying the phone when a call is waiting.
The audit slice is built; the approval gate, reviewer, card and notification are
not built. The audit is independent of the gate and shipped first.

## Decisions

1. **Gate scope:** consequential calls only. Reads inside `/workspace` and
   harmless navigation stay free.
2. **Card:** above the Chat composer, in Chat.
3. **Waiting:** no software timeout. Consequential calls may only run in a
   background task; Chat and proactive runs must file a task instead. The
   reviewer has no tools; it gets the code and the prompt and judges safety.
4. **Buttons:** `Allow` and `Always allow`. `Always allow` persists a scoped
   rule; the reviewer is skipped next time. A waiting task can be stopped from
   Tasks.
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

The app records Pi's tool-call events for the audit, but it is not on Pi's
tool-call path for enforcement. Enforcement must be a guest extension that asks
the app, not the app watching events. Watching `tool_execution_start` is useful
for the audit but cannot stop anything: the event is emitted before the hook,
and there is no reply channel for tools.

## Audit log

**Where (built):** a `CallAudit` sink in the app, fed by `RpcHarness` for
every harness build. One choke point covers Chat, proactive, task and review
turns. The guest never writes it and cannot edit it.

**What (built):** `calls.jsonl` in the app's workspace support directory, one
record per finished call:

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
- The gate will add `decision` and `policy` fields and `blocked`/`waiting`
  statuses; the built record has neither.

**Tests (built):** `test/rpc_harness_test.dart` feeds a fake process with
codemode start/end and nested calls and asserts the records;
`test/call_audit_test.dart` covers the caps, redaction, rotation and tail.

**Slice 1 (built):** audit only. No gate, no guest change; the Developer Tools
tail is the only UI. It is the evidence the approval rules will need, including
the false positives to tune.

## Approval gate

**Mechanism (not built):** a new `pocket-gate.ts` extension, a new app-side
loopback server (`ApprovalGate`), and a per-build `gate.json` written next to
the other extensions.

1. `buildHarness` writes `workspace/.pocket/gate.json {url, token}` and the
   extension, like the `pocket-devtools.ts` extension written by
   `PiContextWriter.write` and `devtools.json` written by `pocketd.dart`.
2. A `tool_call` hook in the guest posts `{call, parent, tool, args, code,
   token}` to the gate and awaits the answer. There is no gate timeout; the
   wait is the user's.
3. The gate applies the rules. A matching `allow` answers immediately; a
   matching `deny` blocks; everything consequential is `ask`.
4. On `ask`, the gate runs the reviewer (below), then either answers or parks
   the call as a pending approval.
5. The held HTTP response returns `{decision, reason, remember}`; the extension
   returns `{block: false}` or `{block: true, reason}`. The turn continues; it
   is never resumed, because it was never stopped.

**Task-only enforcement:** the same hook runs in every session, but the gate
knows the origin from `gate.json`/`--session-id`:

- Chat (`origin: chat`): a consequential call is **blocked** with a reason that
  tells the model to file a task with `create_task`. Chat never shows the card
  mid-turn and never hangs.
- Proactive (`origin: proactive`): the same refusal, with the same "file a
  task" reason. `create_task` is added to the proactive read-only allowlist
  (`readOnlyToolNames` in `harness_factory.dart`, which does not include it
  yet); it only appends a command, like `post_to_chat` already does.
- Task (`origin: task:<id>`): rules first, then the reviewer, then the card.
  This is the only origin where a consequential call can run.

**Rules (slice 2, local, no model) — not built:**

- `write`/`edit` outside `/workspace` → ask.
- `bash` matching `rm -rf`, `sudo`, `curl|wget` to a non-allowlisted host,
  `chmod 777`, or a pipe to `sh` → ask.
- MCP servers not on the user's connector list → ask.
- Device writes (`input`, `install`, `push`) → ask unless the Developer Tools
  write switch is already on.
- Scripts containing `models.` → the outer call asks (the only way to cover
  `models.classify` / `generateImages`).
- Everything else inside `/workspace` → allow.

**Reviewer — not built:** no tools at all. The app calls the main model with the codemode
script, the nested call, the task goal and the triggering user text (redacted),
plus the rule that fired, and asks for `safe`, `unsafe` or `unsure`. The
reviewer is a plain provider call from Dart, not a Pi turn, so it cannot act on
the phone. On `unsafe` it blocks with the reason; on `unsure` it parks the call
for the card; on any failure it asks (fail closed to the human). Cache the
verdict per script hash for the task. Use the main model for now; the call
belongs in the app so the key never enters the guest.

**The wait:** unlimited by design. The parking request lives in
`ApprovalController` and the task is `waiting`; the harness turn timeout must be
suspended while a decision is pending (the task's 10-minute cap in
`task_runner.dart` and the 15-minute RPC cap in `rpc_harness.dart` both need a
pending flag), otherwise "unlimited" is a lie. AgentService keeps the process
alive while the app is in the foreground; if Android kills the app, the task
fails and the card is cleared. A notification tap after that shows "expired",
not a live card. True survival across process death would need a resumable task
and is out of scope.

**Why not the alternatives:**

| Option | Problem |
| --- | --- |
| Watch `tool_execution_start` in Dart | Cannot stop the call; the event is before execution |
| `ctx.ui.confirm` dialog | Waits on stdin in the guest; plausible deadlock risk inside the codemode worker |
| Abort the turn and replay | The session already holds the tool call; no resume path exists |
| Guest writes an audit/decision file | Two writers, and a compromised guest can skip it |
| Block the Chat turn | The main thread hangs, which is the thing this design forbids |

**Failure modes to design for:**

- App death kills Pi (child process). Clear pending cards, fail the task with
  `approval lost`, and let the notification say so.
- Multiple pending calls from `Promise.all`: queue them; the card shows one at a
  time with a count.
- A denied call is a normal tool error; memoize the deny per script/task so the
  model does not loop.
- Harness restarts (`_syncMcp`, memory, session dirty) must cancel pending
  approvals.
- `Always allow` writes a scoped rule (tool + command/path pattern), not a
  blanket. Rules need a Settings list to revoke them.

## Card and notification

**Card (not built):** an app-owned card above the Chat composer in
`ChatScreen` (which already hosts `_ErrorNote` above `_Composer`), fed by
`ApprovalController extends ChangeNotifier`. State per request: id, task id,
tool, args preview, script excerpt, reviewer reason, status, and the two
buttons.

- `Allow` answers this call only.
- `Always allow` answers and persists a scoped rule; later matching calls skip
  the reviewer and the card. Show the rule in Settings → Permissions with a
  delete action.
- No deny button, per the decision. A task that is never approved stays
  `waiting`; stop it from Tasks. Stopping clears its pending card.
- The card is not a Home `QuestionCard`: a Home action becomes a **new** Chat
  turn, and `Conversation.send` drops sends while busy, so it cannot answer a
  call blocking a task. A Home variant would need a special action like
  `dismiss_home`; leave it for later.
- Queue multiple requests; clear on answer, task stop, task end, and harness
  restart.

**Notification (not built):** a `pocketassistant/approvals` channel, `IMPORTANCE_HIGH`, posted
from a small Kotlin channel (`notify({id, title, body})`). The `PendingIntent`
carries `EXTRA_APPROVAL=<id>` and reuses the `pair=1` pattern: read it in
`configureFlutterEngine` for a cold start and in `onNewIntent` for a warm tap,
then forward it to Dart. Tapping opens Shell → Chat, focused on the card; if the
request is gone, the screen says it expired.

Background runs: a task waiting for approval is exactly the case for the
notification. Proactive runs must file a task, so the notification comes from
that task, not from the proactive turn.

## Trust boundary

The hook is guest code. `PiContextWriter` rewrites extensions on every build, and
`PiConfig.ensureCodemodeOnly` can pin the extension list in `settings.json`, so
tampering is repaired at the next launch — but this is not a hard boundary. The
only hard boundaries remain the app-side proxies (credentials, MCP, GitHub,
pocketd). State this honestly in the UI: the gate is a safety rail, not a
sandbox.

Known bypasses: `models.*` inside codemode (covered only by the coarse script
scan), direct network from the guest outside a tool call, and the outer codemode
call itself. `searchTools` / `describeTool` are read-only and harmless.

## Slices

1. **Audit — built.** `CallAudit`, `RpcHarness` capture, redaction/caps,
   rotation, Developer Tools tail, tests. No guest change.
2. **Rules + task-only gate — not built.** `ApprovalGate` loopback server,
   `gate.json`, `pocket-gate.ts`, conservative rules, `models.` script scan,
   Chat/proactive refusal that tells the model to file a task, `create_task`
   added to the proactive allowlist. No card yet: `ask` parks and logs.
3. **Reviewer — not built.** Dart provider call with the script, call, goal and
   prompt; no tools; `safe`/`unsafe`/`unsure`; fail closed to `ask`;
   per-task cache. Rules still answer the obvious cases.
4. **Card + wait — not built.** `ApprovalController`, `waiting` task status,
   timeout suspension, Chat card with `Allow` / `Always allow`, queue, cleanup.
5. **Notification — not built.** Kotlin channel, high-importance notification,
   intent, expired state.
6. **Always-allow rules UI — not built.** Settings → Permissions list, scoped
   patterns, revoke. `Always allow` can ship dark until this lands.
7. **Hardening — not built.** Pin extensions, review rule false positives from
   the audit, tune the reviewer prompt.

Sizes are roughly: 1 small, 2 medium, 3 medium, 4 medium, 5 small, 6 small,
7 small. No new Dart dependencies in any slice.

## Still open

- The deny path is only "stop the task" (two buttons as decided). Confirm that
  is enough, or add a long-press deny later.
- `Always allow` pattern granularity: exact arg, command prefix, or tool-wide?
  Recommend tool + command prefix/path prefix, shown before saving.
- If the app is killed while a task waits, the task fails. Accept that, or build
  a resumable task later? Recommend accept and record it.

## Not doing

- No app-side "watch and block" — it cannot block.
- No abort-and-replay approval.
- No guest-held token beyond the loopback capability token.
- No automatic approval for MCP or device writes without the user's existing
  switch.
- No resumable task across app death in this scope.