# Harness build cost and MCP churn

Scope for the Pocket agent's report: every harness build rewrites the guest
context and reconnects MCP (10–30 s), tools land a turn late, `mcp.json` can
drop every server, docs land after a release, and a two-line task costs ~2 min.

**Status:** partly shipped. The measured facts below are the baseline measured
on the code at `bc5af37`, kept as written and labelled where they are now
outdated; the shipped items and the status of each ranked fix are marked
inline. The 10–30 s split still needs on-device timing.

## What shipped

- **Timings.** `PerfLog` (`lib/perf/perf_log.dart`) records spans while
  Developer Tools is on: build sub-phases (`context`, `docs`, `changelog`,
  `git`, `proxy`, `total`), harness cold start, model `first_token` and
  `request` headers, turn total/aborted, process CPU, MCP `mint`, slow frames,
  and tool rows folded from `calls.jsonl`. `perf_report` (in `pocket-perf.ts`)
  reads them in the guest. `model/request` rows also carry `promptTokens`,
  `completionTokens` and `cachedTokens` when the provider returns usage; a
  streaming `/chat/completions` body is the only request mutation, adding
  `stream_options.include_usage`.
- **Warm workers.** `WorkerPool` (`lib/agent/worker_pool.dart`) keeps two Pi
  processes warm; tasks, reviews and proactive runs borrow one and switch
  sessions with `new_session` + `get_state` (`lib/agent/rpc_harness.dart`),
  so they no longer build the harness or cold start per run. Workers are built
  with `allowWrites: true, allowTasks: true` and the approval gate
  (`lib/app.dart`, `lib/agent/harness_factory.dart`). Tasks, reviews and
  proactive runs share them; review and proactive consequential calls are
  refused by the gate's origin policy, not by a missing tool.
  `strictTaskTools` (off by default) still cold-starts a task whose planned
  tool list is narrower.
- **Changelog refresh.** `ReleaseHistoryStore` refetches a cache that does not
  contain the installed build (`checkedFor` stops retries for a tag that is not
  published), and offline keeps the stale cache
  (`lib/update/release_history.dart`, issue #22).
- **Not shipped:** tools-late (#1), identical-write hashing (#3), MCP
  safety/reuse (#4–#7), and the `create_task` Task-model guidance in #10.
  `AgentMcp` still mints per Chat build and still stops proxies before writing.

## What one build writes

`buildHarness` runs for every Chat start, for each warm worker the first time
the pool builds it (up to two), and for a task, review or proactive run without
a pool (or a `strictTaskTools` task). With the warm pool, tasks, reviews and
proactive runs do not build the harness. Sizes in the table are from the
`bc5af37` baseline, except the extension count/size and `docs.md` size, which
are refreshed from the current tree (`assets/agent_docs.md`).

| Write | Size | Conditional | Identical? |
|---|---|---|---|
| 10 core extension `.ts` files | ~40 KB | **always** for the core 10; `pocket-memory.ts` when memory is on, `pocket-devtools.ts` and `pocket-perf.ts` when Developer Tools is on | yes |
| `skills/pocket/` tree | ~14 KB | **always** (delete + recreate) | yes |
| `AGENTS.md` | ≤4 KB | **always** carries `agentRules`; user memory appended only when memory is on | yes |
| `workspace/.pocket/docs.md` | ~206 KiB (210,830 bytes) | **always** | yes |
| `workspace/.pocket/changelog.md` | ≤120 KB | **always** | yes |
| `settings.json` (codemode) | small | **always** | yes |
| kernel key / git config / proxies | small | conditions | often |

The 10 core extensions are `home`, `day`, `preview`, `docs`, `changelog`,
`post`, `tasks`, `gate`, `report` and `improvement`; memory, devtools and
perf are conditional. The docs size is today's generated handbook; it grows as
`site/` grows.

`PiContextWriter.write` catches all failures into one `debugPrint`; a failed
write is invisible. The bytes are identical when nothing changed, so most of
the file work is pure churn. It is tens of milliseconds, not the 10–30 s — but
it makes every mtime a lie ("docs.md at 22:10" is the last harness build).

The blocking costs on the same path are: two platform lookups, a ~206 KiB
`rootBundle.loadString` (today's 210,830-byte handbook), a Keystore read (5 s
timeout), and now the changelog
fetch (8 s per request, worst ~24 s). The dominant unknown is Pi's cold start
(a 118 MB binary, the 10 core extensions plus conditional memory/devtools/perf,
skills, MCP connect; baseline measurement).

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

- `ensureChangelog` is on the build path. The 6-hour window is no longer the
  only trigger: a cache that does not contain `installedVersion` is refetched,
  and `checkedFor` stops further fetches for a tag that is not published yet.
  Offline keeps the stale cache (and the stub when there is none). The fetch
  itself is still on the build path and can take up to 8 s per request.
- `docs.md` and `changelog.md` are rewritten on every build even when identical.
  The 22:10 docs mtime is a build, not a release.

## Task overhead

With the warm pool, tasks and reviews take a warm worker and start a
fresh session with `new_session` + `get_state`; they do not call
`buildHarness` or cold-start Pi. A proactive run uses the same pool. The old
two-build, two-cold-start path only remains when there is no pool, for a
`strictTaskTools` task whose planned tool list is narrower than the read-only
set, or for a review/proactive run without a pool:

1. Task: borrow worker → `new_session` → prompt → settle → release.
2. Review: borrow worker → `new_session` → review prompt → settle → release.
3. Chat does not restart before its next turn: background runs never append to
   the Chat session.

`create_task.model` and the Settings Task model still reach `--model`. Measure
with the existing `tasks: run/review` logs before tuning it.

## Ranked fixes

| # | Fix | Files | Win | Risk | Status |
|---|---|---|---|---|---|
| 1 | Let `_prepareTurn` sync MCP (skip the busy guard during prepare, or move the call beside `refreshIfNeeded`) | `chat_screen.dart` | connector changes land the turn they change | verify no double restart | Open |
| 2 | Version-key the changelog refresh (refetch when `installedVersion` is absent), and skip identical writes | `release_history.dart`, `harness_factory.dart` | removes the new 6-h stale window and the 24 s worst fetch | one extra GitHub call per build | Partly: version-keyed refresh shipped; identical-write skip open |
| 3 | Content-hash the context writes: extensions, skills, AGENTS, docs, changelog | `pi_context.dart`, `harness_factory.dart` | truthful mtimes; less churn | a guest edit is restored on divergence | Open |
| 4 | MCP: mint first, stop old proxies last; tmp+rename; keep last-known-good on an empty mint | `agent_mcp.dart` | removes the all-servers-vanish class and the mid-turn outage | token expiry care | Open |
| 5 | One `AgentMcp` (or a session cache) per app, keyed by a connector revision | `connector_settings.dart`, `chat_screen.dart` | the biggest Chat win: no 3-HTTP mint + probe per build | a stale-but-valid session is fine | Open |
| 6 | Move `refreshIfNeeded` off the user's turn (idle/resume) | `chat_screen.dart` | no Nango latency at turn start | a turn may run in the 5-min margin | Open |
| 7 | Delete a stale `mcp.json` when no `AgentMcp` owns this process | `harness_factory.dart`, `agent_mcp.dart` | a cold background run becomes tool-less instead of fatal | MCP absent until Chat mints | Open |
| 8 | Warm task harness: one read-only Pi, `new_session`/`set_model` per task; cold start only for narrowed tools or a context revision | `task_runner.dart`, `rpc_harness.dart` | one build + one cold start per task after the first | audit origin/session; verify `new_session` | Implemented (`WorkerPool` + `new_session`/`get_state`; `strictTaskTools` cold-starts narrower lists) |
| 9 | Reuse the warm task harness for the review (or skip it when blocked) | `task_controller.dart` | one more build + cold start per task | review context is prompt-only anyway | Implemented (review borrows a pool worker) |
| 10 | Model guidance + measure: `create_task` says use the Task model for mechanical work; add build/MCP timings | `pi_context.dart`, `settings_screen.dart`, logs | model time only | quality regression | Partly: build/MCP timings added; Task-model guidance open |

## Slices

1. **Correctness and the regression** (small): #1, #2, #3. #2's
   version-keyed refresh shipped; #1, #2's write skip and #3 remain open.
2. **MCP safety and reuse** (medium): #4, #5, #6, #7. All still open; the
   10–30 s and the dropped servers live here.
3. **Tasks** (medium): #8, #9. Shipped: warm harness and review reuse.
4. **Measure and tune** (small): #10. Timings shipped; the `create_task`
   Task-model guidance is still open.

## What needs the S26

Still to measure on the S26: Pi + proot cold-start time, Nango round-trip and
Keystore read time, warm-worker timings after the first build, whether Pi
re-reads `mcp.json`, whether `set_model` accepts an unfetched id, and whether a
refused MCP socket aborts a turn. `new_session` + `get_state` is implemented
and covered by the fake-Pi tests; on-device timing is unmeasured.

Still worth adding off-device: write-skip hashing, atomic/last-known-good MCP
decisions with a fake Nango + probe, mint reuse by call counting, and the
model/argv plumbing. Version-keyed changelog refresh, `new_session` framing
and warm worker/task reuse already have tests in the suite.

## Open decisions

- Task isolation: decided — warm workers with a fresh `new_session`
  per run (audit rows carry the run's origin and the session id from
  `get_state`).
- MCP session TTL and whether to refresh on resume vs on the next turn.
- Whether `mcp.json` should be deleted or left as last-known-good after a
  process death; deletion is safe, reuse is faster.

## Not doing

A new agent runtime, a second Pi process per task, or moving the context writes
into the guest. The app-side proxies remain the only hard boundary.