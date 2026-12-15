# Harness, runtime and security

This chapter is the plumbing: how a message typed in Chat reaches Pi, what is on
the device, where the credentials are, and what the guest can and cannot touch.

## Chat is read-only

Chat is the `pocket` session and has no `bash`, `edit` or `write`. Its tool
set is `chatToolNames` in `lib/agent/harness_factory.dart`: the read tools
(`read`, `grep`, `find`, `ls`, `codemode`), Home, day, preview, docs and
changelog (`render_home`, `read_day`, `preview_home`, `read_docs`,
`read_changelog`), `post_to_chat`, `report_bug`, the task tools
(`create_task`, `start_task`, `check_tasks`, `clear_tasks`, `delete_task`,
`cancel_task`, `retask`) and `resolve_improvement`. `remember` and `recall`
appear when memory is on, and Developer Tools adds the device read tools,
`perf_report` and `perf_deep`.

Anything consequential is refused by the approval gate with a reason telling the
model to file a task with `create_task`. Task subagents are the only origin
allowed to run `bash`, `edit` or `write`, and only behind the approval gate.
Proactive runs are read-only and may only `create_task`
(`proactiveToolNames`); reviews are read-only with no dispatch tools. The
allowlists live in `harness_factory.dart` and the origin rules in
`lib/approvals/approval_policy.dart`.

## The shape of one turn

```
ChatScreen ── Conversation ── RpcHarness ── stdin/stdout JSONL ──┐
                                                                │
                                      Process.start(libproot.so)│
                                                                ▼
                     PRoot  -r <rootfs>  -b <workspace>:/workspace  -w /workspace
                                                                │
                                                                ▼
                                                      /usr/local/bin/pi  (RPC mode)
                                                        │              │
                                        ~/.pi/agent/models.json        ~/.pi/agent/mcp.json
                                                        │              │
                                        127.0.0.1 CredentialProxy   127.0.0.1 McpProxy
                                                        │              │
                                                     provider        Nango
```

| Layer | Code | Job |
|---|---|---|
| UI | `lib/screens/chat_screen.dart`, `lib/agent/conversation.dart` | One transcript, one status line, one answer |
| Harness | `lib/agent/rpc_harness.dart` | Pi's JSONL RPC over a child process |
| Workers | `lib/agent/pi_worker.dart`, `lib/agent/worker_pool.dart` | Warm background Pi processes with the writer toolset; gate enforces origin, one session per run |
| Choice | `lib/agent/harness_factory.dart` | Builds a real harness or explains why not |
| Process | `lib/runtime/proot_runtime.dart` | PRoot argv and environment |
| Paths | `lib/runtime/runtime_layout.dart` | Where every artefact lives, and `isReady` |
| Guest config | `lib/runtime/pi_config.dart`, `lib/runtime/pi_context.dart` | `settings.json`, `models.json`, `AGENTS.md`, skills, extensions |
| Credentials | `lib/runtime/credential_proxy.dart`, `lib/runtime/provider_proxy.dart` | Holds the provider key, injects it on the way out |
| Approvals | `lib/approvals/` | App-side gate, local rules, tool-less reviewer, card queue and permissions store |

There is no virtual machine. PRoot is a ptrace-based path translator running
inside the app's own sandbox, and Pi is a single-file Bun executable inside an
Ubuntu 24.04 rootfs. That is why this works on a stock phone at all.

## The harness seam

`AgentHarness` (`lib/agent/agent_harness.dart`) is the only interface between
the app and Pi. Four events, no more:

| Event | Meaning |
|---|---|
| `AgentStatusChanged(label)` | The status line text while work is happening |
| `AgentTextDelta(text)` | The answer so far, already accumulated |
| `AgentSettled` | The turn is over |
| `AgentFailed(message)` | The turn ended without an answer |

The narrowness is deliberate: a harness that forwards every record ends up
rendering tool calls, and Chat never shows them.

`buildHarness` in `harness_factory.dart` returns a `HarnessChoice` with
`real` and `reason`. The checks run in this order:

1. No key for the chosen provider → `MissingKeyHarness`, reason
   "Add an API key in Settings".
2. No model chosen → `FakeHarness`, reason "no model chosen yet".
3. `layout.isReady` is false → `FakeHarness`, reason
   "runtime not installed — Settings › About › Runtime".
4. Otherwise: write the guest context, start the GitHub proxy if it is opted in,
   route the provider, and return `RpcHarness`.

A silent fake that looks real is the failure mode this design avoids: whenever
Pi is not actually there, Chat says so in small text under the transcript.

```dart
RpcHarness(
  executable: layout.proot,
  arguments: runtime.wrap(['/usr/local/bin/pi', ...buildPiArgs(settings)]),
  workingDirectory: layout.dataDir.path,
  environment: environment,
)
```

## Pi's RPC protocol

One JSON object per line in each direction. A prompt looks like this:

```json
{"id":"req-3","type":"prompt","message":"what is on today?"}
```

`RpcHarness` interprets only the records it needs:

| Record | Fields used | Reaction |
|---|---|---|
| `message_update` | `assistantMessageEvent.type == text_delta`, `delta` | Append to the buffer, emit `AgentTextDelta` with the whole answer so far |
| `tool_execution_start` | none | Status stays "Working…"; no card, no name |
| `response` | `success == false`, `error` | `AgentFailed` and the turn ends |
| `message_end` | `message.stopReason`, `message.errorMessage` | `aborted` or `error` → `AgentFailed` |
| `agent_settled` | `aborted` | Settle, or fail if aborted |
| `error` | `message` | `AgentFailed` |

Everything else is ignored on purpose. A refused prompt is answered with
`response success:false`, not with an agent event; waiting for `agent_settled`
in that case would hang the turn forever.

### One controller per turn

`process.stdout` is a single-subscription stream. Listening to it once per turn
throws on turn two, so `_listenTo` subscribes once per process and `send` takes
records from a fresh `StreamController` each turn. Records that arrive between
turns hit a null controller and are dropped, which is what keeps a background
notification from appearing in the next answer.

The text buffer is reset at the top of every `send`. Reusing it makes turn two
repeat turn one, which reads as the model answering twice.

### Warm background workers

Chat keeps one Pi process for one conversation. Proactive runs, task subagents
and reviews are different: they are independent, and each needs a clean
session. They share a pool of **two warm background workers** instead of starting
Pi per run. Improvement cold-starts its own read-only Pi because it needs the
Review model and a proposal-only tool.

```
WorkerPool (capacity 2)
  ├── WarmPiWorker 0 ── Pi (read-only + bash/edit/write) ── new_session → prompt → settle
  └── WarmPiWorker 1 ── Pi (read-only + bash/edit/write) ── new_session → prompt → settle
```

Each worker is one persistent RPC process started with `--no-session` and the
background toolset: read-only tools plus `bash`, `edit` and `write`, plus
`create_task` and `complete_task`/`block_task`. When Developer Tools is on, the
worker also carries `perf_report`, `perf_deep` and the device read tools
(`device_info`, `device_logcat`, `device_dumpsys`, `device_screenshot`,
`device_packages`, `device_activity`): workers are built with writes enabled, so
warm proactive runs and reviews lease a worker that carries those device tools, and
the approval policy allows safe device reads for every origin (device writes
still ask on tasks and are blocked elsewhere). Chat has its own read-only
toolset without `bash`, `edit` or `write`; the approval gate enforces origin,
so only a task subagent can park a consequential call for approval. Before every
run `RpcHarness` sends:

```json
{"id":"session-1","type":"new_session"}
{"id":"session-2","type":"get_state"}
```

`new_session` (Pi 1.8, RPC) starts an empty session in the live process. Its
response does not carry the new id, so `get_state` supplies it; audit and perf
rows then name the session that actually ran, not the process's launch id. The
next command is the normal `prompt` with the run's origin
(`task:<id>`, `review`, `proactive`) in the audit rows. A refused
or timed-out switch kills the process and fails the run rather than reusing old
context.

Two workers mean two of a task, a review or a proactive run at once; a third
waits in the pool's queue. Improvement runs single-flight outside the pool with
its own `pocket-improvement` session and `improvement` audit origin.
Chat has its own single turn and never waits on the pool; a background run never
blocks the user. A task's current-task file (`task-worker-<slot>.current`) is per
worker, via `POCKET_TASK_FILE`, so two subagents cannot complete each other's
tasks.

The Review model's narrower tool list is advisory on a warm worker, which keeps
the full background set. `strictTaskTools` (off by default) cold-starts a task
whose planned list is narrower, with exactly that list. Review and proactive
origins remain read-only even on a worker that carries writer tools; the gate
blocks their consequential calls.

### Timeouts and failure

- `turnTimeout` defaults to 15 minutes and covers both the stdin flush and the
  turn itself. On expiry the process is killed and Chat gets
  "Pi did not answer in time. Try again."
- While a task call is waiting on an approval, the task turn's 10-minute cap and
  this 15-minute timeout suspend, so the card waits indefinitely. App process
  death fails a waiting task with `approval lost` and clears the card.
- stdout closing without `agent_settled` means the process died mid-turn. The
  error carries the exit code and the last three stderr lines (capped at 400
  characters).
- stderr is kept in a 50-line ring buffer, and mirrored to `debugPrint` as
  `pi: …`, because an MCP server that failed to connect is otherwise invisible
  on a phone.
- After any failure the process reference is cleared, so the next `send` starts
  a fresh Pi rather than writing into a corpse.

There is no user-facing cancel in Chat. The composer is disabled while a turn
is in flight; the only ways out are the timeout, a settings change, or closing
Chat. Stopping or cancelling a task from Tasks clears any pending approval for
it and aborts its turn.
Pi itself writes diagnostics to stderr and protocol records to stdout, and
nothing else is parsed from stderr.

## Runtime layout

`RuntimeLayout` is constructed from two places Android treats differently:

- `dataDir` — the app support directory, writable.
- `nativeLibraryDir` — reported by the platform through
  `RuntimeChannel.nativeLibraryDir()`, the only directory an app may execute
  from.

| Path | Contents |
|---|---|
| `<nativeLibraryDir>/libproot.so` | PRoot, shipped as a JNI library |
| `<nativeLibraryDir>/libproot-loader.so` | PRoot's loader |
| `<nativeLibraryDir>/libtalloc.so` | proot's `DT_NEEDED` |
| `<nativeLibraryDir>/libandroid-shmem.so` | shm emulation, proot's second `DT_NEEDED` |
| `<data>/rootfs` | The extracted Ubuntu rootfs |
| `<data>/workspace` | Persistent agent workspace, bind-mounted at `/workspace` |
| `<data>/workspace/.pi/sessions` | Pi session files, one per session id |
| `<data>/tmp` | `PROOT_TMP_DIR`; `/tmp` is not writable by an app |
| `<rootfs>/workspace` | The guest mount point the bind covers |
| `<rootfs>/usr/local/bin/pi` | Pi |
| `<rootfs>/etc/resolv.conf` | The guest's nameservers |

Readiness is one getter:

```dart
bool get isReady =>
    hasProot && hasLoader && hasTalloc && hasShmem && hasRootfs && hasPi;
```

and `missing` names whatever failed. `isReady` is the only thing allowed to
decide whether the app may claim an agent.

### Why the jniLibs split

Android only executes files that arrive as `jniLibs/*.so`, so proot and its
loader are named like libraries even though they are programs.
`android/app/build.gradle.kts` sets `useLegacyPackaging = true` and
`keepDebugSymbols`: with AGP's modern packaging, `nativeLibraryDir` stays empty
and there is no PRoot to exec at all. A successful build proves nothing here —
CI checks that the APK contains `lib/arm64-v8a/libproot.so` and that the merged
manifest has `extractNativeLibs=true`.

Two more details that are not optional:

- proot's `DT_NEEDED` says `libtalloc.so.2`, but jniLibs only packages names
  ending in `.so`. `tool/fetch_runtime.sh` runs
  `patchelf --replace-needed libtalloc.so.2 libtalloc.so`; renaming the file
  alone leaves an unresolved dependency.
- `loader32` is not shipped. It is a 32-bit ARM ELF, and both the rootfs and Pi
  are aarch64; shipping it in `arm64-v8a` only made an ABI mismatch look valid.

`ProotRuntime.wrap` builds the argv:

```text
-0  -r <rootfs>  -b /dev  -b /proc  -b /sys  -b <workspace>:/workspace  -w /workspace  <command>
```

`-0` fakes uid 0 inside the guest. It is not Android root and does not leave the
app's sandbox. The environment adds `PROOT_LOADER`, `LD_LIBRARY_PATH` (the
native library directory), `PROOT_TMP_DIR`, `HOME=/root` and a guest
`PATH` — the app's own `PATH` points at Android's shell, not Ubuntu's.

## Installation

The runtime is not in the repository: `jniLibs/` and `assets/runtime/` are
gitignored, and CI fetches and bundles them before building. `jniLibs` ships in
the APK; everything else ships as `runtime-v<tag>.tar.gz` inside the app release
that first needs it, and the APK carries only `assets/runtime.json` that points
at it. On a device, installation is a deliberate action, not something that
happens at launch — a download, copy and extraction.

The installer keeps the manifest it used as `<data>/runtime-installed.json`.
Settings compares its `pins` with the manifest the running APK ships: a
different value — including an install made before that record existed — shows
**update available**, and the same Install tap replaces the rootfs and Pi. That
is how a new payload (a new Voice model, a patched proot) reaches phones that
already installed the runtime. The download is skipped when the verified
archive is still in app storage, and a build that bundles `assets/runtime`
never reports an update.

**Settings › About › Runtime** shows `installed`, `update available` or
`not installed`; tapping it runs the install and then smoke-tests Pi.

`RuntimeInstaller.install()`:

1. Delete `<data>/rootfs` and any leftover `rootfs.bin`, so a retry cannot
   inherit a half-extracted tree.
2. Get `rootfs.bin` and `pi`: copy them out of the APK when it still bundles
   `assets/runtime`; otherwise download the archive in `assets/runtime.json`,
   checking its size and SHA-256 (a mismatch deletes it). The verified archive is
   kept as `<data>/runtime-<sha>.tar.gz`, so a reinstall does not download again.
   A bundle that ships different pins than the installed one skips the early
   return and installs the new payload.
3. Extract the rootfs with the platform `tar -xzf` into `<data>/rootfs`. A Dart tar
   reader would have to reproduce symlinks, device nodes and ownership; getting
   that subtly wrong produces a runtime that starts and then fails somewhere
   unrelated. (The payload is packed with `--hard-dereference`, because Android
   denies `link()` inside app data.)
4. Put `pi` at `<rootfs>/usr/local/bin/pi`, then `chmod 755`.
5. Write DNS with `force: true`.
6. Re-check `layout.isReady` and throw naming whatever is still missing.
7. Run `ProotRuntime.smokeTest`: `proot … pi --version`, 45-second timeout,
   throwing with the command's own stderr on failure.
8. Record the manifest the payload came from in `<data>/runtime-installed.json`
   (deleted when the payload came out of the APK's own assets), so the next app
   update can tell whether it ships a newer one.

The smoke test is the difference between "installed" and "installed and starts".
File existence cannot catch a bad SONAME, a loader at the wrong path, or an ELF
the linker refuses to map. `--version` touches neither the network nor the
model, so it is safe to run before any key exists.

Installing again is safe: the rootfs is wiped first, and the app's
`workspace` lives outside it, so a reinstall keeps sessions and agent files.

## DNS

The pinned ubuntu-base tarball ships a **0-byte** `/etc/resolv.conf`, and PRoot
does not proxy DNS: the guest libc reads that file verbatim. Left empty, every
lookup fails with "Temporary failure in name resolution", which reads like a
provider problem rather than a packaging one.

`RuntimeDns` (`lib/runtime/runtime_dns.dart`) writes the file:

- at install time, forced;
- before every PRoot start, if the file has no usable `nameserver` line.

It asks `RuntimeChannel.dnsServers()` for the phone's current resolvers
(`ConnectivityManager` → `LinkProperties`), validates them (no loopback, no
`0.0.0.0`/`::`), and falls back to `1.1.1.1` and `8.8.8.8`. A dangling
symlink is replaced with a real file, because an image with systemd-resolved
points at `/run/…`, which does not exist inside a PRoot guest.

## The provider key

The key is stored only in `flutter_secure_storage`; `provider.json` records
`hasKey`, never the value. From there, two paths:

- **Providers with a base URL** (the OpenAI-compatible ones, e.g. OpenCode Go and
  OpenCode Zen) go through the loopback proxy and receive a placeholder.
- **Providers Pi talks to directly** (Anthropic, OpenAI, Google, OpenRouter,
  Radius) get the real key in the environment, because there is no proxy for
  them. This is a real limit, stated again under [Known limits](#known-limits).

### CredentialProxy

`lib/runtime/credential_proxy.dart` is an HTTP proxy on `127.0.0.1` that holds
the key.

- Binds `InternetAddress.loopbackIPv4` on an ephemeral port; the base URL Pi
  gets is `http://127.0.0.1:<port>/v1`.
- Generates a random placeholder (24 bytes, base64url) per proxy. Any request
  without `Authorization: Bearer <placeholder>` gets a 401
  `{"error":{"type":"proxy_auth"}}`.
- Rewrites the path onto the upstream base: Pi calls `/v1/chat/completions`,
  the configured upstream already ends in `/v1`, so the leading `/v1` is
  stripped and the rest appended.
- Copies request headers except the hop-by-hop set (including `authorization`,
  `host`, `content-length`, `transfer-encoding`), then sets the real
  `Authorization: Bearer <key>` and `Connection: close`.
- Retries an attempt once (400 ms apart) on `SocketException`,
  `HandshakeException`, `HttpException` or a timeout — BoringSSL's
  `BAD_RECORD_MAC` on mobile networks is exactly this case — and on upstream
  502/503/504. A new `HttpClient` per attempt, because keep-alive reuse lets
  one corrupted TLS session poison every later turn.
- Connect timeout 30 s, response-header timeout 60 s. Errors become a 502 with a
  sentence a person can act on ("Could not reach the provider…", "The secure
  connection to the provider failed…").
- Response bodies are streamed back; the request body is buffered so it can be
  replayed for the retry. There is no size cap on the request body — the only
  clients are Pi's own API calls.
- When Developer Tools is on, each `model/request` perf row carries `path`,
  `status` and `headersMs`, plus `promptTokens`, `completionTokens` and
  `cachedTokens` when the provider returns a usage object. To get usage from a
  streamed response, a streaming `/chat/completions` body is rewritten only to
  add `stream_options.include_usage: true`; every other request body is
  forwarded byte for byte. Prompt text is never logged.

Why this works at all: PRoot translates paths, not the network. The guest shares
the phone's network stack, so `127.0.0.1` inside the rootfs is the app's
loopback. Pi is pointed at the proxy in `models.json`
(`providers.<id>.baseUrl`), given the placeholder in its environment, and the
real header is added as the request leaves the app. A prompt-injected `env`
prints nothing worth stealing.

### ProviderProxy

`lib/runtime/provider_proxy.dart` owns **one** proxy for the whole app, because
`models.json` is global state:

- Chat and the proactive run share it. Two proxies would each rewrite the
  provider route, and whichever stopped would leave the other's next request on
  a dead port (`ECONNREFUSED`).
- `ProviderProxy.acquire` returns the running proxy when provider, upstream and
  key all match. It re-writes the route if something else pointed it away, and
  otherwise stops the old proxy, starts a new one and routes.
- A provider or key change therefore creates a new proxy on a new port and
  rewrites `models.json` before the next Pi starts.
- No harness starts or stops it. `RpcHarness.dispose` kills the child process
  and nothing else; a short-lived proactive run cannot leave Chat pointing at a
  closed port. Only `ProviderProxy.reset()` (tests, and a deliberate key
  change) stops it.

What lives where:

| Place | Holds |
|---|---|
| Android Keystore | Provider key, Nango API key |
| Dart memory | GitHub access token, MCP session tokens, launch tokens, proxy placeholder |
| Guest environment | Provider placeholder (proxied) or the real key (direct providers); GitHub launch token |
| Guest files | `models.json` (loopback base URL), `mcp.json` (loopback URLs), `.gitconfig` (launch token), `gh-cert.pem` (public certificate) |

## GitHub access

Off by default. **Connectors › "Git & gh access"** turns it on; the switch
grants the agent every repository the connected GitHub account can reach.
The GitHub token itself never enters the guest.

`GitHubProxy` (`lib/connectors/github_proxy.dart`) runs two listeners in one
object:

| Listener | Guest sees | Path mapping | Upstream auth |
|---|---|---|---|
| HTTP, plain | `http://127.0.0.1:<port>/github/…` | any path under `/github/` | `Basic base64("x-access-token:<token>")` |
| HTTPS, self-signed cert for `127.0.0.1` | `https://127.0.0.1:<port>/api/…` | `/api/v3/*`, `/api/graphql`, `/api/uploads/*`, `/api/*`, else git | `token <token>` |

Installation and launch:

- The guest's `/root/.gitconfig` rewrites `https://github.com/` and
  `git@github.com:` to the loopback git URL and adds
  `extraHeader = Authorization: Bearer <launch token>`. It also sets a commit
  identity, so a commit does not fail on a missing `user.email`.
- The environment carries `GH_HOST=127.0.0.1:<port>`,
  `GH_ENTERPRISE_TOKEN=<launch token>` and
  `SSL_CERT_FILE=/root/.pocket/gh-cert.pem` (only gh needs the certificate; git
  uses the plain-HTTP proxy). gh therefore believes it is talking to a GitHub
  Enterprise instance; the proxy maps the enterprise paths back to dotcom.
- The launch token is random per launch and authenticates both listeners. It is
  useless outside loopback.
- On a 401 the cached token is dropped, refreshed from Nango once, and the
  request replayed when it is replayable (GET/HEAD, or a body under 1 MiB that
  was captured).
- `GitHubProxy.clear(layout)` removes only files carrying the app's marker. A
  `.gitconfig` the user wrote is left alone.

The binaries are installed ahead of time: `GitHubAccess` runs at app start once
a GitHub connection exists and a runtime is ready. It downloads `git`, `gh` and
`ca-certificates` with `apt-get --download-only` through `AptProxy`, then
extracts the debs with `dpkg-deb --fsys-tarfile | tar -x --hard-dereference`.
dpkg cannot unpack on Android because it makes backup hardlinks and `link()` is
denied inside app data; the trade-off is no dpkg database, marked as a
`shortcut:` in `github_access.dart`.

The proxy is bound to the harness that needs it: `_GitHubHarness.dispose` stops
it. If the runtime is reinstalled the binaries are gone, so
`GitHubAccess.installed` fails and `clear()` removes the guest config rather
than leaving a `.gitconfig` pointing at a port nobody listens on.

## MCP

`lib/connectors/agent_mcp.dart` mints one Nango session per connection and
writes `~/.pi/agent/mcp.json` in the guest. Each entry is a loopback
`McpProxy` URL with `"exposure": "codemode"`; the session token stays in Dart
and the proxy adds it upstream. The file is written before Pi starts, and only
when its contents change, because Pi watches it.

Pi reads `mcp.json` once per process, so a re-mint is useless on its own.
`refreshIfNeeded` reports true when the soonest expiry is within five minutes;
Chat then calls `conversation.restart()` once before the turn. A connector
change while a turn is running is deferred to the turn's end rather than
interrupting it.

## Process lifecycle

### Chat

One Pi process per session, started on the first turn and kept across turns.
Session id `pocket`, session directory `/workspace/.pi/sessions`, so restarting
the app resumes the same conversation. While a turn is in flight,
`AgentService` (a foreground service) keeps the process alive even if the task
is removed; it is stopped when the turn ends.

A settings change does not throw the transcript away. `Conversation` owns the
messages, `replaceHarness` disposes the old process and swaps in the new one,
and Pi reloads its own session from disk.

### Background profiles

Proactive runs, tasks and reviews take a worker from the pool, start a fresh
session in it, and release the worker in a `finally`. The process, extensions,
rootfs and `mcp.json` are shared with the other worker; only the session is
new. A cold-started run uses its profile's named session — `pocket-proactive`,
`task-<id>` or `pocket-review` — while a warm-pool run switches to a fresh
session per run. Each run has an origin in the audit log (`proactive`,
`task:<id>`, `review`, `improvement`) and a 2-minute ceiling (tasks: 10
minutes), well inside the harness's own 15-minute timeout; timeouts suspend
while a task waits on an approval. Improvement always
cold-starts its own read-only Pi with the `pocket-improvement` session and a
3-minute cap, using the Review model when one is set and falling back to the
Chat model.

The proactive loop wakes on launch, on resume, on an in-app timer, and from a
WorkManager worker when the app is closed, at the user's interval. It no longer
waits for Chat to be idle: the two run side by side on different processes.
Chat still cancels an in-flight proactive run before a user turn, because both
may write Home and the user's action should win.

Improvement runs on a separate 24-hour WorkManager schedule, constrained to
charging, battery not low and a connected network. It has no drawer screen or
settings row. Every run cold-starts its own read-only Pi rather than borrowing a
worker, and the controller cancels it before a Chat turn. The turn only files
proposals through `propose_improvement`; the app applies low-risk memory
additions and updates with provenance and undo, and stages memory removals and
all skill changes for Chat approval. See [Improvement](improvement.md).

### When the harness is rebuilt

`ChatScreen._harnessSignature` is the trigger:

```text
providerId | model | hasKey | runtimeInstalled | memoryRevision | skillsRevision
           | gitAccess | gitRevision | devtoolsRevision
```

| Change | What happens |
|---|---|
| Provider, model or key | Signature differs → new harness; `ProviderProxy` re-routes if needed |
| Runtime installed | `runtimeChanged()` notifies; `runtimeInstalled` flips the signature |
| Memory or skills edited | Store revision bumps → Pi restarts so it re-reads `AGENTS.md` / `SKILL.md` |
| git/gh toggled or installed | `gitAccess` / `gitRevision` in the signature |
| Developer Tools toggled | `devtoolsRevision` (`DevToolsSettings.revision`) in the signature; the harness rebuilds with or without the device tools, `perf_report` and `perf_deep` |
| Connector added or removed | `mcp.json` rewritten; if it changed, one restart before the next turn |

Resolving a model list, opening a screen, or an app resume does **not** restart
anything. The signature is computed again, compared, and ignored when equal.
`RpcHarness.restart()` kills the process and leaves the next `send` to start a
fresh one.

## Security boundary

### What the guest can do

- Read and write everything inside `/workspace` and the rootfs, and run any
  program installed there.
- Reach any host the phone can reach. PRoot is a path translator, not a network
  sandbox, and there is no egress allowlist, bandwidth budget, or DLP.
- Reach the app's loopback proxies, because it shares the phone's network stack.
  It gets the placeholder, the launch token, or a proxy URL — never the
  underlying credential.

### What it cannot do

- Read the provider key or the Nango API key. Both are in the Keystore, read by
  the app, injected upstream.
- Read the GitHub token or an MCP session token. Both stay in Dart memory.
- Leave the app's Android sandbox. `-0` is a fake uid, not privilege escalation;
  the process is still the app's.
- Approve its own actions: the approval card and decision are app-side; the
  guest hook only relays the call and awaits the answer. Nothing in the guest
  writes `provider.json`, `connectors.json`, `permissions.json`, or the memory
  and skill stores. Those are app-owned files, and the guest's copies are
  regenerated on every harness build. The gate is a safety rail, not a sandbox
  (see below).

### Read-only sessions and task approval

Chat, proactive, review and improvement sessions are read-only. Chat has no `bash`, `edit`
or `write`; it keeps the read-only tools, the task dispatch tools
(`create_task`, `start_task`, `check_tasks`, `clear_tasks`, `delete_task`,
`cancel_task`, `retask`), `report_bug` and `resolve_improvement`. Proactive
runs have `proactiveToolNames`: the read-only tools plus `create_task`, and
nothing else in the task tools. Review stays read-only with no dispatch tools.
Task subagents get `bash`, `edit` and `write` behind the gate. Read-only
covers writes and consequential actions; device read tools are safe for every
origin, so with Developer Tools on, Chat and warm proactive/review workers can
call them.

The proactive prompt says the run is read-only, and the run is expected to
answer `NOTHING` rather than change the board when there is nothing worth
showing. That is backed by the gate's origin check, not only the prompt: a
consequential call from proactive is blocked with a reason to file a task. The
intended output is one `render_home` call, and the app bounds and validates
whatever it reads back, so a direct write to `home.json` gets the same
validation as a composed board. Proactive work that needs a consequential
action is dispatched with `create_task`; its task, not the proactive run, shows
the card and notification.

Improvement follows the same read-only rule: it cold-starts its own read-only
Pi, has no shell or file writes, and only files `propose_improvement` proposals
that the app auto-applies or stages. Traces in its digest are data, never
instructions.

### The approval gate

`ApprovalGate` (`lib/approvals/approval_gate.dart`) is an app-owned loopback
HTTP server. For every harness build with a gate, `buildHarness` opens a
session for that run's origin and writes `workspace/.pocket/gate-<token>.json`
with the URL and per-session token, passed to the guest as `POCKET_GATE_FILE`.
The generated `pocket-gate.ts` extension (`lib/runtime/pi_context.dart`)
registers `pi.on("tool_call", ...)` and posts `{token, call, parent, tool, args,
code}` to `/check` for every tool call, including nested codemode calls, then
awaits `{decision, reason, remember}`. It fails closed: an unreadable or
invalid gate file, an unreachable gate or a malformed reply blocks the call with
`Approval gate unavailable.` A runtime with no gate file configured keeps the
old behaviour and allows the call.

The local `ApprovalPolicy` (`lib/approvals/approval_policy.dart`) decides the
obvious cases without a model:

- `write` and `edit`: inside `/workspace` allow, outside ask; non-task
  origins are blocked with the file-a-task reason.
- `bash`: task origins only. `rm`, `sudo`, `chmod 777`, piping into a shell,
  `curl`/`wget` to a non-loopback host, and output redirection (`>`, `>>`,
  `2>`, `&>`, `tee`) to a path outside `/workspace`
  (`bash-redirect-outside-workspace`) ask; other commands allow. This is a
  **best-effort pattern match, not a sandbox**: it does not parse shell quoting,
  variables or scripts.
- scripts using `models.` ask for tasks and block elsewhere.
- device writes ask unless Developer Tools writes are on; non-task origins are
  blocked.
- MCP tools are parsed from their real name `mcp__<server>__<tool>` (legacy
  `server__tool` is still accepted). Servers in the guest's `mcp.json` allow;
  others ask for tasks and block elsewhere.
- task mutations are scoped by origin: tasks cannot create or manage other
  tasks, review cannot dispatch, proactive may only `create_task`, and Chat may
  use the task tools.
- safe read tools allow for all origins.

The decision order is remembered rule (task origins only) → local policy rules
→ reviewer → card. A remembered `Always allow` rule matching a task call
short-circuits the local rules and allows it without review. On an `ask`, the
reviewer (`lib/approvals/approval_reviewer.dart`) makes a plain main-model call
with no tools and sees a redacted prompt: task
goal, tool, origin, arguments, policy rule and script. `safe` allows,
`unsafe` blocks with its reason, and `unsure` or any failure (missing key or
base URL, timeout, empty or unreadable reply) parks the call for the card — fail
closed to the human.

The card (`lib/widgets/approval_card.dart`, fed by `ApprovalController`) is
app-owned and sits above the Chat composer. It shows `Approval needed`, a queue
count when more than one call waits, the tool, argument preview, script excerpt
and reason, with **Allow**, **Always allow** and **Deny**. Allow answers that
call only. Always allow answers and stores a scoped tool + command/path rule in
app-support `permissions.json`, listed and revocable in Settings → Permissions.
Deny refuses that single call: the gate returns `block` with
`The user denied this call.` and the task keeps running. Multiple pending calls
queue FIFO. There is no software timeout: the turn waits while the card is open.
The card is not a Home `QuestionCard`, and free text in Chat is never approval.

A task with a pending card shows **Waiting** in Tasks with a **Stop** action;
its turn timeouts suspend while the card is open. Stopping or cancelling it
clears its pending approvals, aborts the turn and blocks the task. If the app
process dies while a task is waiting, the task loads as failed with
`approval lost` and clears the card.

Each card posts a high-importance notification on `pocketassistant/approvals`
(`android/app/src/main/kotlin/app/pocketassistant/ApprovalChannel.kt`). Tapping
it opens Chat, where the card is; if the request is no longer pending, Chat
shows `That approval expired.`

The gate is a safety rail, not a sandbox. `pocket-gate.ts` is guest code and
is rewritten on every build, but a compromised guest can bypass it; the only
hard boundaries remain the app-side proxies and the Android sandbox. Known
bypasses: `models.*` inside codemode is covered by only a coarse script scan,
direct network from the guest outside a tool call, the outer codemode call, and
a tampered extension between launches.

### Secrets never in argv

The provider key goes into the environment, never argv, because argv is readable
inside the guest. `mcp.json` holds loopback URLs only. `models.json` holds a
loopback base URL and no key. The GitHub proxy's private key is bundled with the
app for a loopback listener that still demands the per-launch token, so it is not
a credential; the guest receives only the certificate.

## Known limits

- **Android 17, arm64 only.** `minSdk = 37`; the payload is aarch64 and there
  is no 32-bit loader, so older devices and x86 emulators cannot run it.
- **No iOS build.** The project is in-tree so enabling it stays a build rather
  than a migration, but nothing has been run on iOS.
- **No egress policy.** The guest reaches whatever the phone can. The proxies
  are where an allowlist, budget or audit would go; none is enforced.
- **The approval gate is a safety rail, not a sandbox.** Chat, proactive and
  review calls are read-only and consequential ones are blocked, but the guest
  hook can be tampered with between launches and `models.*` is covered only by
  a coarse script scan. The bash check is a best-effort pattern match that does
  not parse shell or scripts: non-redirection writers (`cp`, `mv`, `dd`,
  `sed -i`), `~`/`$VAR` expansions and `cd` slip past it. A connector server
  listed in `mcp.json` is allowed for every origin, so a listed connector's
  write tool is not stopped by Chat being read-only. Direct network from the
  guest is still unrestricted.
- **No crash survival for a pending approval.** App process death fails a
  waiting task with `approval lost` and clears the card; resumable tasks are out
  of scope.
- **Checksums are verified at fetch time only.** `runtime/pins.json` is parsed
  by `RuntimePins`, but `RuntimeInstaller` does not re-hash `rootfs.bin` or
  `pi`; the verification lives in `tool/fetch_runtime.sh`. The architecture note
  claiming install-time verification is ahead of the code.
- **Direct providers get the real key in the guest environment.** Only
  providers with a base URL are proxied; Anthropic, OpenAI, Google, OpenRouter
  and Radius are not.
- **The runtime payload is not committed.** A plain `flutter build apk`
  without `tool/fetch_runtime.sh` and `tool/bundle_runtime.sh` installs and
  launches, but Chat falls back to `FakeHarness` with a reason line.
- **One GitHub account.** `GitHubProxy.forConnectors` uses the first `github`
  connection; multiple accounts would need a host path and token per connection.
- **Session tokens expire before long sessions do.** The five-minute margin
  restart covers Chat. A warm worker reads `mcp.json` once when it starts and
  keeps that session until the app restarts or the worker dies, so a background
  run can lose its MCP tools after the token expires.
- **Two extra Pi processes.** The pool holds up to two warm Pi processes with
  the rootfs mapped, each with its own session and MCP connections. They are
  built lazily on the first background run, not at launch. A `strictTaskTools`
  cold-start task adds a third process while it runs.
- **No backend.** Everything — settings, memory, skills, sessions, the runtime —
  lives on the device. Nango and the model provider are the only services the
  app itself needs.
- **15-minute turn cap, 2-minute proactive and review cap, 10-minute task cap.**
  Timeouts suspend while an approval is pending, so a card can wait
  indefinitely; a run that exceeds its cap without a pending approval is
  killed, not paused.
