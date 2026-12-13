# Harness build cost and MCP churn

Scope for the Pocket agent's report: every harness build rewrites the guest
context and reconnects MCP (10–30 s), tools land a turn late, `mcp.json` can
drop every server, docs land after a release, and a two-line task costs ~2 min.
This is a design, not an implementation. Measured facts are from the code at
`bc5af37`; the 10–30 s split still needs on-device timing.

## What one build writes

`buildHarness` runs for every Chat start, task run, proactive run and review.

| Write | Size | Conditional | Identical? |
|---|---|---|---|
| 8 extension `.ts` files | ~25 KB | **always** | yes |
| `skills/pocket/` tree | ~14 KB | **always** (delete + recreate) | yes |
| `AGENTS.md` | ≤4 KB | memory on | yes |
| `workspace/.pocket/docs.md` | 165 KB | **always** | yes |
| `workspace/.pocket/changelog.md` | ≤120 KB | **always** | yes |
| `settings.json` (codemode) | small | **always** | yes |
| kernel key / git config / proxies | small | conditions | often |

`PiContextWriter.write` catches all failures into one `debugPrint`; a failed
write is invisible. The bytes are identical when nothing changed, so most of
the file work is pure churn. It is tens of milliseconds, not the 10–30 s — but
it makes every mtime a lie ("docs.md at 22:10" is the last harness build).

The blocking costs on the same path are: two platform lookups, a 162 KB
`rootBundle.loadString`, a Keystore read (5 s timeout), and now the changelog
fetch (8 s per request, worst ~24 s). The dominant unknown is Pi's cold start
(a 118 MB binary, 9–11 extensions, 7 skills, MCP connect).

## MCP: the drop and the turn-late bug

- Only `ChatScreen._start`/`_syncMcp` mint. Tasks/proactive/review read
  `mcp.json`.
- A mint runs on **every** Chat build, including `markGitReady`: one Keystore
  read, `connections()` + `integrationTools()` + `createAgentSession()` per
  connection, and a reachability probe (3 s/4 s per URL). The probe cache is
  per-instance and thrown away.
- `write()` starts with `await _stopProxies()`; the on-disk file points at dead
  ports while Chat or a task may be mid-turn. It then writes the live file
  non-atomically (`writeAsStringSync`).
- If the Keystore times out, connections are empty, Nango throws for every
  connection, or every probe fails transiently, `servers.isEmpty` **deletes**
  `mcp.json` and restarts Pi. The model loses every MCP tool with no signal.
- A process death leaves `mcp.json` pointing at loopback ports that no longer
  exist. A WorkManager proactive run builds no `AgentMcp`; a refused MCP socket
  can abort the run outright.
- `mcp.json` is never byte-identical because `McpProxy` binds a random port, so
  the "only when contents change" guard never fires and Pi restarts every time.
- **Tools a turn late is deterministic:** `_prepareTurn` runs inside
  `Conversation.send` after `_busy = true` and calls `_syncMcp()`, whose first
  line returns when `conversation.busy`. The dirty flag is cleared after the
  turn, so a connector change is applied on the next turn, always.

## Changelog and docs

- `ensureChangelog` is on the build path. The fetch is gated by a 6-hour window
  measured from fetch time, not the installed version. A release published at
  22:08 is invisible to `read_changelog` until the window expires — on a
  per-push canary channel, the agent usually answers from a stale cache.
- `docs.md` and `changelog.md` are rewritten on every build even when identical.
  The 22:10 docs mtime is a build, not a release.

## Task overhead

One task costs two `buildHarness` calls and two cold Pi starts (task + review),
then a third when Chat recycles its session:

1. `task-current` + `buildHarness` (all of the writes above).
2. Cold Pi for `task-<id>` (extensions, skills, MCP connect, empty session).
3. One model turn; `complete_task` is now seen within ~1 s.
4. `_reviewNext`: a second `buildHarness` + cold Pi on `pocket`.
5. `onSessionChanged` → Chat restarts Pi before its next turn.

`create_task.model` and the Settings Task model do reach `--model`, but with
~90 s of a 120 s task fixed, the model is a second lever. Measure with the
existing `tasks: run/review` logs before tuning it.

## Ranked fixes

| # | Fix | Files | Win | Risk |
|---|---|---|---|---|
| 1 | Let `_prepareTurn` sync MCP (skip the busy guard during prepare, or move the call beside `refreshIfNeeded`) | `chat_screen.dart` | connector changes land the turn they change | verify no double restart |
| 2 | Version-key the changelog refresh (refetch when `installedVersion` is absent), and skip identical writes | `release_history.dart`, `harness_factory.dart` | removes the new 6-h stale window and the 24 s worst fetch | one extra GitHub call per build |
| 3 | Content-hash the context writes: extensions, skills, AGENTS, docs, changelog | `pi_context.dart`, `harness_factory.dart` | truthful mtimes; less churn | a guest edit is restored on divergence |
| 4 | MCP: mint first, stop old proxies last; tmp+rename; keep last-known-good on an empty mint | `agent_mcp.dart` | removes the all-servers-vanish class and the mid-turn outage | token expiry care |
| 5 | One `AgentMcp` (or a session cache) per app, keyed by a connector revision | `connector_settings.dart`, `chat_screen.dart` | the biggest Chat win: no 3-HTTP mint + probe per build | a stale-but-valid session is fine |
| 6 | Move `refreshIfNeeded` off the user's turn (idle/resume) | `chat_screen.dart` | no Nango latency at turn start | a turn may run in the 5-min margin |
| 7 | Delete a stale `mcp.json` when no `AgentMcp` owns this process | `harness_factory.dart`, `agent_mcp.dart` | a cold background run becomes tool-less instead of fatal | MCP absent until Chat mints |
| 8 | Warm task harness: one read-only Pi, `new_session`/`set_model` per task; cold start only for narrowed tools or a context revision | `task_runner.dart`, `rpc_harness.dart` | one build + one cold start per task after the first | audit origin/session; verify `new_session` |
| 9 | Reuse the warm task harness for the review (or skip it when blocked) | `task_controller.dart` | one more build + cold start per task | review context is prompt-only anyway |
| 10 | Model guidance + measure: `create_task` says use the Task model for mechanical work; add build/MCP timings | `pi_context.dart`, `settings_screen.dart`, logs | model time only | quality regression |

## Slices

1. **Correctness and the regression** (small): #1, #2, #3. Fix tools-late, the
   stale changelog, and make the writes idempotent. Ship first.
2. **MCP safety and reuse** (medium): #4, #5, #6, #7. The 10–30 s and the
   dropped servers live here.
3. **Tasks** (medium): #8, #9. Warm harness and review reuse.
4. **Measure and tune** (small): #10; use the existing `tasks:` logs and add
   `harness: build <ms>` / `mcp: mint <ms>`.

## What needs the S26

Pi + proot cold-start time, Nango round-trip and Keystore read time, whether Pi
re-reads `mcp.json`, whether `new_session` works with a fixed session id/dir,
whether `set_model` accepts an unfetched id, whether a refused MCP socket
aborts a turn, and whether a warm harness serves a second task identically.

Off-device testable: write-skip hashing, atomic/last-known-good MCP decisions
with a fake Nango + probe, mint reuse by call counting, version-keyed changelog
refresh, `new_session` framing with the fake Pi, warm task reuse with a fake
harness, and the model/argv plumbing.

## Open decisions

- Keep task isolation per session, or reuse one warm task session with
  `new_session`? Warm saves a cold start; per-task sessions keep audit clean.
- MCP session TTL and whether to refresh on resume vs on the next turn.
- Whether `mcp.json` should be deleted or left as last-known-good after a
  process death; deletion is safe, reuse is faster.

## Not doing

A new agent runtime, a second Pi process per task, or moving the context writes
into the guest. The app-side proxies remain the only hard boundary.