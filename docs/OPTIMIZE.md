# Optimize: timing every layer of the runtime

Scope for an on-device performance tool the agent can call. This is a design,
not an implementation. The binaries named here were checked against the
artefacts in `runtime/pins.json` (Pi 1.8.0, ubuntu-base 24.04.3, termux proot)
on 2026-12-13; anything that needs the S26 says so.

## The layers, and what can actually measure each one

| # | Layer | Tool | Verdict |
|---|---|---|---|
| 1 | Flutter frames (build, raster, jank) | `WidgetsBinding.addTimingsCallback` → `FrameTiming`; `dumpsys gfxinfo` via adb | **Works now.** Built into the SDK, no binary |
| 2 | Dart work outside frames (tap → send, harness build, installer) | `Stopwatch` + `dart:developer` `Timeline`; DevTools for a deep look | **Works now.** Only 2 `Stopwatch`s exist today (`task_controller.dart`) |
| 3 | Model round trip (TTFT, total, per-request) | Timestamps inside `ProviderProxy` (`lib/runtime/provider_proxy.dart`) | **Works now.** The proxy is the only place that sees the request |
| 4 | MCP mint + reachability probe | Timestamps in `AgentMcp.write` / `McpProxy` | **Works now.** `docs/HARNESS_COST.md` asks for these numbers |
| 5 | Pi cold start, extensions/skills/MCP load | Wall clock from `Process.start` to the first RPC record | **Works now.** No instrumentation inside Pi needed |
| 6 | Per-tool execution | Pi's own `tool_execution_end.durationMs` | **Already recorded** in `CallAudit` (`calls.jsonl`) |
| 7 | Guest CPU vs waiting (Pi, proot overhead) | `/proc/<pid>/stat` utime/stime + `/proc/<pid>/task/*/stat`, sampled; `top -b`, `dumpsys cpuinfo` | **Works now.** Cheap, no privileges |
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
  Only Chat's run gets it in the allowlist (a Developer Tools build); the
  proactive and task runs never do.
- `perf_deep({ seconds, layer })` — `sched`/`freq`/`binder` via perfetto, or a
  native sample via simpleperf on the app pid tree; writes the trace to
  `workspace/.pocket/perf/`, returns the path, a summary and the size. Behind
  the same Developer Tools toggle, because it is a device-wide capture and
  produces tens of MB.

Data source: one append-only `perf.jsonl` next to `calls.jsonl`, same
rotation (1 MB, two files). Rows: `{ts, layer, name, ms, meta}`. Rows are
buffered in memory and written on a 2 s timer and at turn end, so the frame
timings callback never touches the disk. The reporter reads `perf.jsonl` plus
the rotated `perf.1.jsonl` and takes tool durations from `calls.jsonl`
(`CallAudit`), so a tool call has one duration, not two.

Two model numbers, and they are not the same: `model/first_token` (rpc_harness)
is the first text delta after the prompt, which is what the user waits for;
`model/request`'s `headersMs` is the app proxy reaching the provider's response
headers, earlier than any token. The report names both.

Sampler (not built; slice 1 takes one `/proc` read before and after a turn
instead): while `RpcHarness` has a turn open, read the proot/pi `/proc` entries
every 500 ms and fold the deltas into the turn's summary. Two numbers per
process: CPU time and RSS. On a 16 KB-page Android 17 device the whole tree is
a handful of pids, so this is cheap; do not sample while idle.

## Slices

1. **Spans and the report (no new binary).** `PerfLog`, spans for harness build
   phases, model request (with time to headers), cold start, first token, slow
   frames and a per-turn CPU delta, plus `pocket-perf.ts` and `perf_report`.
   Built behind the Developer Tools switch; `test/perf_log_test.dart`,
   `test/rpc_harness_test.dart` and the off-state checks in
   `test/harness_factory_test.dart` / `test/pi_context_test.dart`. The report
   math in `pocket-perf.ts` has no in-repo test, because there is no JS test
   harness here.
2. **Deep dive.** `perf_deep` → `adb shell perfetto` (system trace, no new
   payload). Add `android:profileable` and ship the NDK `simpleperf` as
   `libsimpleperf.so` beside `libadb.so` for native sampling.
3. **Only if proven on device.** Bun inspector attach; without a WebSocket
   target it stays an experiment.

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
