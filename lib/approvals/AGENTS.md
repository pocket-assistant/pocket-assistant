# lib/approvals — approval gate, reviewer, permissions

- `ApprovalGate` is an app-owned loopback HTTP server. Each harness session
  writes `workspace/.pocket/gate-<token>.json` and passes it to the guest as
  `POCKET_GATE_FILE`; every `/check` must present that session's token. The
  token is a per-session capability, not a credential; never log it or put it
  anywhere but the guest config. The gate is fail-closed: malformed input,
  unknown tokens, exceptions and unreachable-gate requests block.
- `pocket-gate.ts` is the guest `tool_call` hook; it must await the app's
  `{decision, reason, remember}` before the tool runs, including nested
  codemode calls. There is no gate timeout in the guest or the app. The guest
  blocks with `Approval gate unavailable.` on a bad/missing referenced config or
  request failure; only a legacy runtime with no gate file configured is allowed
  through as before.
- Origin is enforced app-side: Chat, proactive, review and improvement are
  read-only origins; their consequential calls are blocked with a reason to file
  a task and never create a card. Proactive may only `create_task` among
  mutations. Only `task:<id>` origins may park for approval, and remembered
  rules only apply there.
- Rules run first and are local: write/edit outside `/workspace`, risky bash
  patterns, bash redirections/`tee` outside `/workspace`
  (`bash-redirect-outside-workspace`), `models.` script scan, device writes
  unless the Developer Tools write switch is on, and unlisted MCP servers ask;
  safe calls inside `/workspace` allow. The bash gate is a best-effort pattern
  match, not a shell parser: non-redirection writers (`cp`, `mv`, `dd`,
  `sed -i`), `~`/`$VAR` expansions, `cd` with relative paths, heredocs and
  `xargs tee` slip past. A listed MCP server is allowed for every origin, so a
  connector write tool is the known exception to Chat being read-only.
  MCP tool names parse `mcp__<server>__<tool>` with legacy `server__tool`
  fallback. `resolve_improvement` and `propose_improvement` are safe. Keep the
  rules conservative and explicit; the reviewer must not be what catches obvious
  cases.
- The reviewer is a plain app-side main-model provider call with no tools, given
  the script, call, task goal (passed as both `taskGoal` and `userText`), and
  rule in a redacted prompt.
  `safe` auto-allows the ask-level call, `unsafe` blocks with a reason, and
  `unsure` or any failure falls through to the human card — fail closed to the
  human, never fail open.
  Cache verdicts by origin plus canonical tool, args and code JSON.
- `ApprovalController` is app-owned: FIFO queue, the card above the Chat
  composer (`Allow`, scoped `Always allow` and `Deny`), and the high-importance
  notification (`pocketassistant/approvals`, `EXTRA_APPROVAL` opens Chat).
  `Allow` answers one call; `Deny` refuses that single call (the gate blocks
  with "The user denied this call.") and the task continues. `Always allow` only
  writes a scoped tool + exact command/path (tool-wide when there is no target)
  rule to app support `permissions.json`, listed and revoked in
  Settings → Permissions; never a blanket rule.
- A task waiting on approval is `TaskStatus.waiting`. The task turn's 10-minute
  timeout and `RpcHarness`'s 15-minute timeout suspend while pending, so there
  is no software timeout. Stopping/cancelling clears pending approvals and
  aborts the turn. App process death fails a waiting task with `approval lost`,
  clears the card, and a stale notification tap shows expired.
- The gate is a safety rail, not a sandbox. The hook is guest code rewritten
  each build; it does not protect against a compromised guest. Known bypasses:
  `models.*` outside the coarse script scan, direct network outside a tool
  call, and the outer codemode call. Do not let docs or UI overclaim; extension
  pinning and rule/reviewer tuning are slice 7.
- The gate has not been run on a device yet: the PRoot hook (nested codemode calls), the notification and its cold/warm tap, the card and Waiting UI, Settings → Permissions and the reviewer's real latency are all unverified on the S26.
- Tests live in `test/` and cover the gate server/token, rules, origin
  enforcement, reviewer fail-closed and caching, controller queue and
  permissions scoping, waiting timeout suspension, the card, and notification
  expiry. Any change to a rule, decision or waiting path gets a test.
