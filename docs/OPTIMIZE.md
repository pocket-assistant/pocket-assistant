# Optimize: timing every layer of the runtime

Scope for an on-device performance tool the agent can call. `PerfLog`,
`perf_report` and `perf_deep` are built behind Developer Tools; the remaining
native sampling and the Bun inspector experiment are not built. The binaries
named here were checked against the artefacts in `runtime/pins.json` (Pi 1.8.0,
ubuntu-base 24.04.3, termux proot) on 2026-12-13; anything that needs the S26
says so.

## The layers, and what can actually measure each one

| # | Layer | Tool | Verdict |
|---|---|---|---|
| 1 | Flutter frames (build, raster, jank) | `WidgetsBinding.addTimingsCallback` → `FrameTiming`; `dumpsys gfxinfo` via adb | **Built.** Slow frames land in `PerfLog`; the SDK callback needs no binary |
| 2 | Dart work outside frames (tap → send, harness build, installer) | `PerfLog.span` driven by `Stopwatch`; `dart:developer` `Timeline` and DevTools for a deep look | **Built.** Spans exist in `buildHarness`, `RpcHarness`, `CredentialProxy`, `AgentMcp` and slow Flutter frames |
| 3 | Model round trip (TTFT, total, per-request) | Timestamps inside `CredentialProxy` (`lib/runtime/credential_proxy.dart`) | **Built.** The proxy is the only place that sees the request's headers and usage |
| 4 | MCP mint + reachability probe | Timestamps in `AgentMcp.write` / `McpProxy` | **Partly built.** Mint is spanned in `AgentMcp.write`; the probe is not |
| 5 | Pi cold start, extensions/skills/MCP load | Wall clock from `Process.start` to the first RPC record | **Built** as the `harness/cold_start` span in `RpcHarness`. No instrumentation inside Pi needed |
| 6 | Per-tool execution | Pi's own `tool_execution_end.durationMs` | **Built** in `CallAudit` (`calls.jsonl`) |
| 7 | Guest CPU vs waiting (Pi, proot overhead) | `/proc/<pid>/stat` utime/stime summed over the process tree; `top -b`, `dumpsys cpuinfo` | **Built** as one read before and one after a turn in `RpcHarness`. Continuous sampling and RSS are not built |
| 8 | Kernel: sched, wakeups, freq, thermal, IO | `perfetto` / `atrace` through the shipped adb (`libadb.so`) | **Works via adb.** On-device binary, since Android 10 |
| 9 | Native function-level stacks (which function is hot) | `simpleperf` (NDK) through adb, `record -p <pid> --call-graph fp` | **Works via adb** once the app is `android:profileable`; not in the system image, must be shipped |
| 10 | Guest syscall/libc tracing | `strace`, `ltrace`, `perf record` *inside* the rootfs | **Not viable**, see below |
| 11 | Interpreter function-level (JS inside Pi) | Bun's own profiler: `--cpu-prof`, `BUN_INSPECT` | **Blocked**, see below |

## The four constraints that decide the design

1. **PRoot owns ptrace on every guest process.** It is a ptrace-based path
   translator, so a guest `strace`/`perf`/gdb would need to attach to a
   process that already has a tracer. Expect "Operation not permitted" or a
   hang. Not a build problem; a nesting problem.
2. **Ubuntu-base ships no profiler.** The rootfs has `top`, `ps`, `vmstat`,
   `free` and nothing else. No `strace`, `perf`, `ltrace`, `valgrind`, `gdb`,
   `hyperfine`. Adding them means more pinned debs and a ~20-50x slowdown for
   callgrind; both are poor trades for an interactive in-app tool.
3. **Pi's CLI refuses Bun's flags.** `pi --cpu-prof` → "Unknown options:
   --cpu-prof, --cpu-prof-dir" (verified on 1.8.0). `NODE_OPTIONS` is ignored.
   `BUN_INSPECT=127.0.0.1:9229` **does** open a port and answers
   `/json/version` ("Browser": "Bun", protocol 1.3), but no WebSocket target
   was attachable on the compiled binary (`/json/list` empty, `/` and the
   usual paths return 404). So function-level JS attribution through the
   inspector is *not* proven; treat it as an experiment, not a dependency.
4. **Android blocks `perf_event_open` for apps** (`perf_event_paranoid=3`,
   seccomp). Sampling the app and its guest children is only sanctioned through
   the adb shell path the app already ships, which is exactly what
   `simpleperf` and `perfetto` are for. `simpleperf` additionally needs the
   app to be `android:profileable` in a release build (debug is already
   debuggable).

## What this means

Layers 1-7 need **no new binary at all**, and they are where the user-visible
time goes (cold start, model round trip, tool calls, MCP). Layers 8-9 give true
kernel and function-level detail, but only on demand, through adb, and with a
manifest flag. Layer 10 is out. Layer 11 is an experiment.

A profiling tool that ships a profiler into the rootfs would be solving the one
layer that cannot be solved that way.

## Shape of the tool

Not an MCP server. The app already writes JSON for the guest to read
(`home.json`, `day.json`, `docs.md`), and an extension is a file write plus a
`registerTool`. `mcp.json` would cost a mint, a proxy, a token and a restart,
and `codemode: only` hides declared tools anyway.

So: the app appends to `workspace/.pocket/perf.jsonl`, and a generated
`pocket-perf.ts` computes the report in the guest. No server to keep alive, no
token, works in a background run.

Everything here is behind the Developer Tools switch, the same gate as the
devtools extension: off means no `perf.jsonl`, no `/proc` scan, no frame
timings callback, no `pocket-perf.ts`, and `perf_report` is not in Pi's
allowlist. A normal build records nothing.

Two tools, both read-only:

- `perf_report({ window })` — per-layer spans for the last N turns: frames,
  harness build, cold start, first token, model headers, tool durations, guest
  CPU. Returns one compact JSON with p50/p95 and the slowest spans, not a trace.
  It is added to the allowlist whenever Developer Tools is on, for every build
  that passes `devtools` (`buildPiArgs`): Chat, task cold builds, and the
  warm workers shared by tasks, reviews and proactive runs. Those builds also
  receive `device_*` and `perf_deep` when they allow writes (Chat, tasks and
  warm workers); only a cold proactive or review build omits Developer Tools.
- `perf_deep({ seconds })` (built) — a system trace through the phone's own
  perfetto (`sched`, `freq`, `binder_driver`, `gfx`, `view`), 2–30 s with a
  10 s default. It writes to `/data/misc/perfetto-traces` and falls back to
  `/data/local/tmp` because perfetto's SELinux domain cannot write the latter;
  the trace is copied to `workspace/.pocket/perf/`, with the path, size and
  exact command returned. There is no `layer` parameter and no simpleperf
  capture yet. Behind the same Developer Tools toggle, because it is a
  device-wide capture and produces tens of MB.

Data source: one append-only `perf.jsonl` next to `calls.jsonl`, same
rotation (1 MB, two files). Rows: `{ts, layer, name, ms, meta}`. Rows are
buffered in memory and written on a 2 s timer and at turn end, so the frame
timings callback never touches the disk. The reporter reads `perf.jsonl` plus
the rotated `perf.1.jsonl` and takes tool durations from `calls.jsonl`
(`CallAudit`), so a tool call has one duration, not two.

Two model numbers, and they are not the same: `model/first_token` (rpc_harness)
is the first text delta after the prompt, which is what the user waits for;
`model/request`'s `headersMs` is the app proxy reaching the provider's response
headers, earlier than any token. The request row also carries
`promptTokens`, `completionTokens` and `cachedTokens` when the provider returned
a usage object. The report distinguishes first token from headers.

Sampler (not built): while `RpcHarness` has a turn open, read the proot/pi
`/proc` entries every 500 ms and fold the deltas into the turn's summary. Two
numbers per process: CPU time and RSS. Slice 1 ships a coarse version instead:
one `/proc` scan of the process tree before the wait and one at turn end,
writing a single `proc/cpu` span in milliseconds with no RSS. On a 16 KB-page
Android 17 device the whole tree is a handful of pids, so this is cheap; do not
sample while idle.

## Slices

1. **Spans and the report — built.** `PerfLog`, spans for harness build
   phases, model request (with time to headers and token counts), cold start,
   first token, slow frames and a per-turn CPU delta, plus `pocket-perf.ts` and
   `perf_report`. Behind the Developer Tools switch; tested by
   `test/perf_log_test.dart`, `test/rpc_harness_test.dart` and the off-state
   checks in `test/harness_factory_test.dart` / `test/pi_context_test.dart`.
   The report math in `pocket-perf.ts` has no in-repo test, because there is no
   JS test harness here.
2. **Deep dive — partly built.** `perf_deep` runs `adb shell perfetto` for a
   system trace. `android:profileable` and the NDK `simpleperf` as
   `libsimpleperf.so` beside `libadb.so` for native sampling are not built.
3. **Only if proven on device — not built.** Bun inspector attach; without a
   WebSocket target it stays an experiment.

## Needs the S26

- Whether `perfetto` on this Samsung build allows `sched`+`freq` from shell
  without root (usually yes) and what a 10 s trace costs.
- Whether `simpleperf` from the NDK samples a `profileable` release build and
  its guest children, or only the app process.
- Pi cold-start and first-token numbers, so the report has a baseline.
- Whether `/proc` sampling at 500 ms is invisible to frame times.

## Not doing

Installing `strace`/`perf`/`valgrind` into the rootfs. A second agent runtime.
Editing Pi. An "optimizer" that changes settings by itself: it reports, the
agent decides, the user approves.
