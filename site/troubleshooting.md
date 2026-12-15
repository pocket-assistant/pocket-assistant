# Troubleshooting

Most failures are one of five things: the runtime payload is missing, no usable
provider key/model is set, a proxy route points at a dead port, a connector never
made it into `mcp.json`, or the day data was never granted or fetched. Work from
the symptom to the layer, and read the device log before changing code.

The chapters with the design behind these checks are
[Harness, runtime and security](harness.md), [Connectors and MCP](connectors.md),
[Home and A2UI](home.md), [Proactive Chief](proactive.md) and
[Releases and updates](releases.md). Build-side fixes are in
[Development and testing](development.md).

## Chat says "runtime not installed"

This is the app working as designed, not a crash. `buildHarness` checks the key
and model first, then `RuntimeLayout.isReady`. If any of the six runtime pieces
is missing, it returns `FakeHarness` with the reason:

```text
runtime not installed — Settings › About › Runtime
```

The same sentence appears in small text under the transcript, and Settings →
About → Runtime shows **not installed**. `FakeHarness` answers, so it is easy to
mistake the app for working.

### On the device

1. Open Settings → About → Runtime.
2. Tap **Install** and leave the app in the foreground. It copies roughly 146 MB
   of assets and extracts the rootfs; this is not instant.
3. The installer deletes a partial rootfs and stale archive before extracting, so
   a failed attempt can simply be retried. It does not touch memory, chat or
   settings.
4. At the end it runs `pi --version` through PRoot. A failure is shown with the
   command's own stderr, not a generic "install failed".

If the tap does nothing or the row stays **checking…**, the platform channel did
not answer. Check logcat for `pocketassistant/runtime` or `copyAsset` errors and
relaunch the app.

### From a build

A fresh checkout has no payload. The two directories are gitignored, so a local
build bundles them and installs from the APK:

```sh
bash ./tool/fetch_runtime.sh /tmp/rt
bash ./tool/bundle_runtime.sh /tmp/rt
flutter build apk --debug
```

Check the APK, not just the build log:

```sh
APK=build/app/outputs/flutter-apk/app-debug.apk
unzip -l "$APK" | grep -E 'lib/arm64-v8a/(libproot|libproot-loader|libtalloc|libandroid-shmem)|assets/runtime/(rootfs.bin|pi)'
```

All six entries must be present:

```text
lib/arm64-v8a/libproot.so
lib/arm64-v8a/libproot-loader.so
lib/arm64-v8a/libtalloc.so
lib/arm64-v8a/libandroid-shmem.so
assets/runtime/rootfs.bin
assets/runtime/pi
```

If the APK is missing them, the bundle step did not run or ran against the wrong
directory. A *release* APK has the four jniLibs, the bundled adb client
(`libadb.so` and its libraries) and `assets/runtime.json`, and no
`assets/runtime/`: the payload is downloaded from the app release its manifest
names
(`runtime-v<tag>.tar.gz` in that release, or an older one whose pins match) on
first install, so "not installed" there means the download or its checksum
failed, and Settings shows which. For a local build, present but still not
installed means the extraction did not produce a complete rootfs; reinstall from
Settings and read the installer's error.

### The Runtime row says "update available"

That is not a failure. The APK ships a `runtime.json` whose `pins` differ from
the manifest recorded when the runtime was installed
(`<data>/runtime-installed.json`), which happens after an app update that
brought a new payload, and once after updating from a build that predates that
record. Tapping the row re-downloads the tar once (about 150 MB after
extraction), replaces the rootfs and Pi, and keeps sessions, memory and
settings: they live in `workspace` and app storage, outside the rootfs. The row
returns to **installed** when the recorded pins match the APK's manifest.

`tool/verify_runtime.sh` checks the shipped ELFs themselves:

```sh
bash ./tool/verify_runtime.sh
```

It reports AArch64, every `DT_NEEDED` as system/bundled/missing, and the minimum
`PT_LOAD` alignment. A missing NEEDED or a non-AArch64 file is a payload bug, not
a device bug.

## A key or model is missing

The failure order in `buildHarness` is deliberate: credentials before runtime.

| What Chat says | What happened | Where to fix it |
|---|---|---|
| **Add an API key in Settings** | No readable key, or the provider has no environment mapping | Settings → API key |
| **no model chosen yet** | A provider is selected but its model is empty | Settings → Model |
| **Pi rejected the prompt** / **Pi stopped: invalid api key** | The key reached the provider and was refused | Settings → API key, then re-check the model |
| **No models yet. Tap Refresh** | The live list was never fetched or the fetch failed | Settings → Model → Refresh |

For OpenCode Go and Zen, the model list is fetched live. An empty cached list
means no model is chosen by design; the app does not guess. Steps:

1. Settings → Provider, choose the provider.
2. Settings → API key, paste the key, save. Saving fetches the model list; a
   list that appears is the proof the key works.
3. Settings → Model, choose an id. The app does not auto-pick.
4. Return to Chat. `_onSettingsChanged` rebuilds the harness; no app restart is
   needed.

If the key was saved but Settings still says **not set**, the Keystore read
failed. Re-enter the key. If the provider is OpenCode and the list shows an HTTP
status, the key or the network is the problem, not the model picker.

Built-in providers use hardcoded model ids, so a model that disappears upstream
fails at the first request. Check the provider's current id rather than assuming
the app's list is current.

## Pi process errors and ECONNREFUSED

Unreadable failures usually arrive through one of these messages:

| Message | Meaning |
|---|---|
| **Pi could not start: ...** | `Process.start` failed: proot is missing or not executable |
| **Pi did not answer in time** | The turn exceeded the 15-minute timeout, or stdin never flushed |
| **Pi exited before answering (code N). ...** | stdout closed before `agent_settled`; the tail is the last stderr lines |
| **Pi stopped: ...** | A `message_end` error or an exception while reading the turn |
| **Pi rejected the prompt: ...** | Pi answered `response success:false`; usually a credential or provider error |
| **The turn was aborted before an answer arrived** | `agent_settled aborted` or `stopReason aborted` |

The device log is the first place to look:

```sh
adb logcat | grep -F 'pi: '
```

`RpcHarness` forwards Pi's stderr to `debugPrint('pi: ...')` and keeps the last
50 lines. Chat shows only the last three lines / 400 characters of that tail, so
the log has the full sentence. Look for:

- `Temporary failure in name resolution` — see DNS below.
- `401`, `403`, `invalid api key` — provider credential.
- `ECONNREFUSED` — a loopback proxy route is stale.
- `Cannot find module` or an extension parse error — a generated extension is
  broken; relaunching the app regenerates the guest files, and the source is in
  `pi_context.dart`.

### ECONNREFUSED

The provider key never enters the guest. `buildHarness` starts or reuses one
app-wide `ProviderProxy`, points Pi's `models.json` at its loopback URL, and
gives Pi a placeholder key. If `models.json` names a port where nothing is
listening, every request fails with `ECONNREFUSED`.

There is **one** `ProviderProxy` for Chat and the proactive run, in
`lib/runtime/provider_proxy.dart`. Do not "fix" this by starting a proxy per
harness: a second proxy rewrites the global route, and whichever harness stops
first leaves the other pointing at a dead port. That is the bug the shared
object exists to prevent.

What to do:

1. Relaunch the app. This is the reliable reset: the static proxy is recreated
   and the route is rewritten before the next harness starts.
2. If it persists, change provider or key in Settings. A different
   provider/upstream/key starts a new proxy and rewrites `models.json`.
3. Check the route and the proxy start in the log. The guest route is
   `rootfs/root/.pi/agent/models.json`, under the provider's `baseUrl`. It must be
   a `127.0.0.1` URL, not the real provider URL.
4. Confirm the placeholder is not being sent to the real provider. Pi should get
   the proxy URL plus the placeholder; the app adds the real `Authorization`
   header upstream.

A provider that has no `baseUrl` in the catalogue is not proxied; it receives its
key directly through the environment variable Pi expects. Those requests can
still fail with 401, but not with `ECONNREFUSED` from our proxy.

### DNS inside the guest

PRoot does not proxy DNS. The guest libc reads `rootfs/etc/resolv.conf`, and the
pinned Ubuntu base ships it empty. `RuntimeDns` writes the phone's active
resolvers through `RuntimeChannel.dnsServers()`, falling back to public
resolvers when Android cannot answer. It runs at install time and before every
PRoot start if the file has no usable `nameserver`.

If Pi reports name resolution failures while the phone is online:

- Toggle airplane mode or change networks, then relaunch; a new network means
  new resolvers.
- Reinstall the runtime from Settings; the install forces a fresh DNS write.
- Do not hand-edit `resolv.conf` inside the rootfs; the next start overwrites it.

`ACCESS_NETWORK_STATE` is declared for this. If the platform returns no servers,
the fallback still gives the guest a resolver.

## An MCP server is in mcp.json but has no tools

MCP tools are not declared as ordinary tools. `codemode.mode` is `only`, and
every server is written with `exposure: codemode`. The model reaches a tool
through a codemode script:

```text
searchTools("list issues")
describeTool("mcp__github__list_issues")
tools.mcp__github__list_issues(...)
```

If a server is in `mcp.json` but the model cannot see its tools:

1. **Check that it is actually reachable.** A server that fails the probe is
   omitted from `mcp.json`; if it is present, the app believed it reachable when
   it was written. The proxy may have stopped since. Ask the model to search
   again, or relaunch the app so `AgentMcp.write()` starts fresh proxies.
2. **Check the exposure.** It must be `codemode`. A `direct` server declares
   tools that `mode: only` then hides, so the tools are invisible twice over.
3. **Check the process age.** Pi reads `mcp.json` once at startup. Adding a
   connector while Chat is open makes the app rewrite the file and restart Pi
   once, before the next turn. If the tool set still looks old, send another
   message or restart the app.
4. **Check the session.** Nango sessions expire. `ChatScreen._send` calls
   `refreshIfNeeded()` before a turn and restarts Pi when the session is near
   expiry, but a connector can still be revoked upstream. Reconnect it on the
   Connectors screen.
5. **Check the log.**
   ```sh
   adb logcat | grep -E 'agent mcp:|mcp proxy:'
   ```
   `agent mcp: <name> -> N tools` means the server was written.
   `agent mcp: <name> is not reachable` means it was omitted.
   `mcp proxy: ...` means the loopback forward failed.

Do not hand-edit `mcp.json`: it is regenerated, and a hand-written entry points
at a server the app is not proxying. Fix the connection, then let `AgentMcp`
rewrite it.

Useful facts when reading the file:

- It lives at `rootfs/root/.pi/agent/mcp.json`.
- Each server's `url` is `http://127.0.0.1:<port>/...`; the Nango session token
  is held by `McpProxy`, never written there.
- A server name is the integration, with `-2`, `-3` for a second or third
  connection to the same integration.
- Every tool in an integration is pinned, ranked reads → writes → unknown →
  destructive.

If the model simply does not search, ask it to use codemode and `searchTools`;
the tools exist, but no ordinary tool name is declared for it to stumble onto.

## git or gh is not available

Git and gh are opt-in and are not in the base rootfs.

| Symptom | Check |
|---|---|
| Chat says git/gh is not installed | The switch in Connectors is off, or the background preinstall did not finish |
| The switch is on but `git` says command not found | The runtime was reinstalled after git/gh were installed; re-enable and wait |
| `gh` says not logged in | The harness started without the GitHub proxy, or the proxy failed |
| `git clone` hangs or refuses auth | The proxy is not listening, or the generated `.gitconfig` is missing |

The path:

1. A GitHub connection exists in Nango. The switch is on the Connectors screen,
   off by default.
2. `GitHubAccess.warm` preinstalls `git`, `gh` and certificates in the
   background once a GitHub connection is present and the runtime is ready. The
   switch then joins the same install; it does not start a second one.
3. `gitRevision` is bumped when the install finishes. Chat includes it in the
   harness signature, so the next turn starts with the tools available.
4. `buildHarness` starts `GitHubProxy`, which writes the app-owned
   `.gitconfig` and certificate and sets `GH_HOST`, `GH_ENTERPRISE_TOKEN` and
   `SSL_CERT_FILE` for Pi. Git uses the plain-HTTP listener via `.gitconfig`,
   so no git CA variable is set.
5. Turning the switch off stops the proxy and clears only the files the app
   wrote. A user's own `.gitconfig` without the app marker is left alone.

If the install fails, the packages are fetched through `AptProxy`, which only
allows Ubuntu archive hosts. A corporate network or a broken guest resolver can
make apt fail even when the rest of the app works. Check:

```sh
adb logcat | grep -E 'github access:|apt proxy:'
```

The error is also shown on the Connectors screen. Retry after the runtime is
ready. A runtime reinstall wipes the rootfs and therefore git/gh; the background
warm or the switch reinstalls them.

The GitHub token itself never enters the guest. `GH_ENTERPRISE_TOKEN` and the
git `extraHeader` are a per-launch proxy token that only works against
`127.0.0.1`. If you can read it from inside the guest, that is expected; it is
not the real credential. Do not paste it into a report.

## Home is empty, stale or clipped

Home is a file, not app state: `workspace/.pocket/home.json`, written by the
`render_home` extension. `HomeController` loads it on open, on resume, on tab
selection and every two seconds while the app is open.

### Empty

An empty Home is often correct. The proactive prompt explicitly allows doing
nothing, and the board is replaced, not patched.

Check, in order:

- Does `home.json` exist? If not, the agent never called `render_home`.
- Is it a JSON list with an `updateComponents` containing at least one
  component? `HomeController` rejects anything else.
- Is it over 256 KB? It is rejected as too large.
- More than 100 messages? It keeps the first 100 and ignores the rest.
- Is Home showing **HOME IS UNAVAILABLE** with an error? That is the controller
  reporting a corrupt or oversized file; the previous board is kept if there was
  one.

Fix: open Home (or ask Chat to compose it) so a fresh `render_home` runs. If
Chat is mid-turn, wait for the turn to settle; the board updates on the next
poll or tab switch.

**Dismiss** is not a failure: it deletes `home.json` and snoozes the proactive
loop. Home shows its empty state until something new is worth showing.
Answering a question on a Home card is different: the app drops the answered
`QuestionCard` locally at once and leaves `home.json` untouched, so the card
stays hidden and returns only if the agent writes it again.

### Stale

Home updates in three ways:

| Trigger | What happens |
|---|---|
| Tab selected | `HomeController.load()` runs |
| App resumed | `load()` and `maybeRun()` |
| Two-second poll | `reloadIfChanged()` re-reads the file and compares a 32-bit FNV-1a hash of its bytes; an unchanged hash skips decoding |

If the board is old while Chat is open, the poll should still catch a write. If
it does not, check that `home.json`'s bytes actually changed — the poll
compares content, not mtime or size — and that the file is under the size cap. A
proactive board can be an interval old by design, and older when the off hours
or the interval skipped a run; the loop checks on
launch, resume, an in-app timer, a WorkManager wake and **Run now**.

### Clipped or cut off

The app applies the top inset and page padding:

```text
SafeArea + padding (16, 8, 16, 24) + root Column gap 16
```

The date caption was clipped before 0.9.1 because the board started at the very
top. If a card is still cut:

- Ask the agent to call `preview_home` and look at the actual PNG. A layout that
  looks fine in JSON can overflow in the rendered surface.
- Reduce the content in the card. `Text` wraps; a tall `Image` or too many rows
  simply makes the page scroll. It is not clipped by the app, but it can be
  below the fold.
- Do not add a second card inside a card or a Row of cards; the catalog is
  designed for a single vertical column.

## The Home preview is stale

`preview_home` returns `workspace/.pocket/home.png`, captured by the app from a
hidden, always-painted copy of Home. The visible Home is offstage while Chat is
open, so it has no painted layer to capture; the hidden copy is what the agent
sees.

Things that are working as intended:

- The preview is the **board**, not the whole screen. It does not include the
  menu, the Chief pill or the tab bar.
- The app captures after a `HomeController` change. If no painted frame exists
  yet, the capture returns null and leaves the old PNG in place.
- `preview_home` does not read whatever PNG happens to exist: it asks the app
  for a capture and waits for `home.png.meta.json` to carry its request id. A
  reply that starts with `stale:` means the app never finished that capture
  (closed, paused in the background, or the board never painted), so the image
  in the same reply is the previous board.
- The hidden copy has the same width, padding and safe area as Home. It is
  behind the opaque tab stack at 1% opacity, so it keeps painting.
- The poll is every 2 seconds while the app is alive. Nothing captures while
  the app is closed.

If the image is old:

1. Open Home once. That forces the visible board to paint, and the next capture
   writes a fresh PNG.
2. Read the `stale:` line before the image: if it says stale, the app was not
   running or not painting, and the PNG is the previous board.
3. Check `home.png.meta.json`'s `capturedAt` against `home.json`'s mtime; a
   newer `home.json` means the PNG is behind. `revision` names the board the
   app captured.
4. Call `preview_home` again; each call asks for a fresh capture.

The capture is a design aid. A failed capture never fails a turn; it just leaves
the previous image.

## Calendar or weather is wrong

The day data comes from two sources: the device calendar and Open-Meteo. Both
are read by the app, never by the guest, and written to `day.json` before a
proactive run and before every Chat turn.

### Calendar

| Symptom | Cause | Fix |
|---|---|---|
| No events at all | `READ_CALENDAR` not granted | Proactivity screen → allow calendar; if denied permanently, Android app settings |
| `calendar.granted: false` in `day.json` | Same | Grant it; the model is instructed to say it is not allowed, not to invent events |
| Wrong times | Device time zone, not the app | Fix the phone's time zone; events arrive as epoch millis and are converted to local time |
| A missing event | It is outside the next 24 hours, or beyond the 20-item cap | That is the read window; the app asks for no more |

The read is read-only, for the next 24 hours, capped at 20 items. The app never
writes an event. If the calendar is granted but empty, the prompt says "nothing";
that is a fact, not a missing permission. Each calendar channel call has a 5 s
timeout, and the Chat day snapshot caps the calendar read at 2 s.

### Weather

| Symptom | Cause | Fix |
|---|---|---|
| No weather card | No city saved, or the fetch failed | Proactivity screen → city |
| Weather for the wrong place | The geocoder resolved a different place of the same name | Use a more specific place name and check `weather.city` in `day.json` |
| Wrong units | Fahrenheit toggle, or the locale default | Proactivity screen → units |
| Stale weather | Proactive cache is 30 minutes; Chat fetches per turn | Expected; **Run now** or the next Chat turn refreshes |
| Weather missing while online | Open-Meteo timed out (Chat 3 s, proactive 8/10 s) | Try again; it is not an app error |

The weather client uses an 8 s connect timeout and waits up to 10 s for response
headers on each request (geocoding and forecast). Proactive runs call it with no
outer cap; the Chat day snapshot caps the weather fetch at 3 s.

A saved city with no result simply means no weather. The app does not fall back
to a guess.

### Times and formatting

- Calendar times are local and formatted as 12-hour labels (`9:30 AM`), not
  `09:30` or `18:00`.
- `day.json` carries `now`, `nowLabel`, `utcOffsetMinutes`, `daypart`, the
  calendar and the weather. `read_day` returns it verbatim.
- If every time is off by a fixed offset, the phone's time zone is wrong, not the
  formatter.
- If the model writes 24-hour times, that is a prompt/skill issue, not a data
  issue; the skills require 12-hour copy.

## Updates and changelog

### No update is offered

The updater reads exactly two assets from the **latest** GitHub release:

```text
version.json
pocket-assistant.apk
```

and compares `versionCode` with the installed app. Check:

- The release's `versionCode` is greater than the installed one. Release
  workflows ignore the `+N` in `pubspec.yaml` and compute a clock code
  (`unix_seconds - 1500000000`); equal or lower means "up to date" forever.
  Bump the base version, not the `+N`, so the new tag is unique (tags are never
  reused); a manual `code` override must also be higher.
- The release is published and is the latest. A draft or prerelease is not
  served by `releases/latest`.
- Both assets are attached with those exact names. A differently named APK is
  invisible to the updater.
- The phone is online when the app launches or resumes. A failed check is quiet;
  it does not show an error.
- `dist/version.json` and the APK were produced from the same build. A manifest
  with a stale size or checksum will download and then fail verification.

### The download fails

| Message | Meaning |
|---|---|
| **The download was incomplete** | Received bytes did not equal `size`; retry, and check the asset is fully uploaded |
| **The download did not match the release checksum** | The APK and `version.json` are from different builds, or the download was corrupted |
| **The update server returned an error** | GitHub returned non-200 for `version.json` or the APK |
| **The update server took too long** | Timeout on check or download |

A failed download is deleted and the stage returns to **available**. Nothing
unverified reaches the installer.

### The installer refuses it

- **Allow installs from Pocket Assistant** means the per-app unknown-sources
  permission is off. The UI opens that settings page.
- **The APK is signed with a different key; uninstall this build first** means
  the installed app and the update were signed differently (for example, a
  locally built debug APK over a release build). Android will not replace one
  with the other. Uninstalling removes app data, including memory, skills and the
  transcript; decide that deliberately.
- **The APK is for a different app** or **version does not match** means the
  release assets are mixed up. Rebuild the assets from one APK.
- "App not installed" without a useful dialog is usually the same signature
  mismatch or a device below Android 17.

### Changelog does not appear

The changelog is the GitHub release body, fetched once per installed version.

- `lib/app_version.dart` defines a `String.fromEnvironment('APP_VERSION')`
  default; both release workflows override it with `--dart-define=APP_VERSION`
  from the build version. A local build without that define uses the fallback,
  which must match `versionName` and the tag `v<version>`. A bumped
  `pubspec.yaml` without a matching define or constant looks for the old tag.
- The tag must exist with a non-empty body. A missing release, an empty body, a
  rate-limited API or an offline launch all skip the dialog quietly.
- `changelog.json` records the version already seen. Once shown, it does not
  show again for that version.
- Settings → Version shows `appVersion` (overridden in release builds, the
  fallback in local builds), not what Android reports. If those disagree, the
  release process is inconsistent.

## The app cannot open its storage

`PocketAssistantApp._load` calls `getApplicationSupportDirectory()`. If that
fails, it shows **Pocket Assistant cannot open its storage, so settings and chat
cannot be saved.** with a **Retry** button. It deliberately does not fall back to
a temp directory: that looks healthy and loses every setting on the next launch.

What to do:

1. Retry. A transient platform failure may clear.
2. Free device storage. The runtime alone is roughly 150 MB extracted, and the
   workspace, transcript and caches live beside it.
3. Relaunch the app.

Do not clear the app's storage as a first move. It deletes `provider.json`,
`memory.json`, `skills.json`, `chat.json`, `proactive.json` and the workspace,
including the board and transcript. That is a last resort, not a cache clear.

Individual stores are more forgiving: a corrupt `provider.json` or
`connectors.json` loads defaults rather than blanking the app, and a corrupt
`memory.json` loads empty. The whole-app error only happens when the support
directory itself cannot be opened.

## Android install and runtime failures

### The APK will not install

| Check | Requirement |
|---|---|
| Android version | Android 17 / API 37 or newer; `minSdk = 37` |
| CPU ABI | arm64-v8a; the runtime payload is AArch64 and there is no 32-bit loader |
| Signature | The update must be signed with the same key as the installed app |
| Space | ~150 MB payload plus the app and extracted rootfs |

A locally built debug APK and a CI release may be signed differently. Installing
one over the other is the most common "App not installed" on a developer phone.
Uninstall first if you accept losing app data, or install the matching build.

### The app installs but PRoot will not execute

The runtime can be present as assets and still be unexecutable. These are the
historical causes, each of which was a device failure:

| Cause | Symptom | Fix |
|---|---|---|
| Modern jniLibs packaging | `nativeLibraryDir` is empty; `Process.start` fails immediately | `useLegacyPackaging = true`; rebuild and reinstall |
| jniLibs missing from the APK | `libproot.so` not in `unzip -l` | Run fetch and bundle before the build |
| `libtalloc.so.2` still in `DT_NEEDED` | Linker fails before `main` | Fetch script retargets it; rerun fetch |
| `libandroid-shmem` missing | Linker stops before proot | Bundle includes it; rerun bundle |
| Loader at the wrong path | PRoot cannot start a tracee | `PROOT_LOADER` points at `libproot-loader.so` beside proot |
| 32-bit loader in arm64 | ABI mismatch that looks valid | `loader32` is intentionally not shipped; do not add it |
| 16 KB page alignment | Android 17 refuses to map a `PT_LOAD` below `0x4000` | `tool/verify_runtime.sh` checks every bundled ELF |
| Hard links in the rootfs | Extraction fails with `link()` denied | The bundle materialises hard links; do not hand-build the tar |
| Absolute or escaping symlinks | toybox tar rejects the archive | The bundle rewrites symlinks relative and checks the escape guard |

The install smoke test is `pi --version` through PRoot. If it fails, the
message includes the command's stderr, for example a linker error or a missing
`libtalloc.so`. Use that sentence before changing anything.

Build-side checks:

```sh
bash ./tool/verify_runtime.sh
unzip -l build/app/outputs/flutter-apk/app-debug.apk | grep 'lib/arm64-v8a/'
```

On the device, a full reinstall of the runtime is safe: it wipes and re-extracts
the rootfs and does not touch the workspace. If a runtime reinstall still fails,
the payload in the APK is wrong; rebuild with fetch and bundle.

## Where to look

### Device log

```sh
adb logcat | grep -E 'pi:|agent mcp:|mcp proxy:|github access:|apt proxy:|home:|update check failed:|docs:'
```

Useful prefixes:

| Prefix | Source |
|---|---|
| `pi: ...` | Pi stderr. The full diagnostics behind Chat's short error |
| `agent mcp: ...` | Session minting, reachability, tool counts, missing servers |
| `mcp proxy: ...` | A loopback MCP forward failed |
| `github access: ...` | The git/gh preinstall or token verification |
| `apt proxy: ...` | Package download through the app proxy |
| `home: ...` | A corrupt or unreadable Home file |
| `update check failed: ...` | A quiet update failure (offline is normal) |
| `docs: ...` | The bundled handbook could not be copied |

`flutter logs` works too when the app is attached to a debug session.

### Files

All paths below are relative to the app support directory unless marked guest.

| File | What it tells you |
|---|---|
| `provider.json` | Provider id, chat model, task model, review model, release channel, base URL, cached models and fetch time. Never the key |
| `connectors.json` | Nango base URL, install id, last four key characters, git opt-in |
| `permissions.json` | Remembered `Always allow` rules (scoped tool and command/path); listed and revocable in Settings → Permissions |
| `memory.json` | Canonical memory entries; the guest gets a rendered copy |
| `skills.json` | Enabled skills and custom skill bodies |
| `proactive.json` | `enabled`, `intervalMinutes`, `offHours`, `city`, `fahrenheit`, `lastRunAt`, `lastOutcome`, `runs`, `runsDate` (no level or seen signals) |
| `chat.json` | The visible transcript (display only; Pi owns the model session) |
| `changelog.json` | The last version whose release notes were shown |
| `release-history.json` | Cached GitHub release history the agent's changelog is built from |
| `improvement.json` | Improvement loop history: last run, outcome and bounded proposals (pending, applied, rejected, undone) |
| `runtime-installed.json` | Manifest of the installed runtime payload (`pins`, used to tell whether a newer payload is available) |
| `workspace/.pocket/home.json` | The A2UI board written by `render_home` |
| `workspace/.pocket/home.png` | The latest captured Home preview |
| `workspace/.pocket/home.png.meta.json` | That capture's request id, time, board revision and size |
| `workspace/.pocket/day.json` | The calendar/weather snapshot `read_day` returns |
| `workspace/.pocket/tasks.json` | The task list the app owns (newest finished tasks kept) |
| `workspace/.pocket/task-commands.jsonl` | Task operations the guest queued for the app to apply |
| `workspace/.pocket/calls.jsonl` | Redacted record of every finished tool call; rotates to `calls.1.jsonl` |
| `workspace/.pocket/perf.jsonl` | Timings written while Developer Tools is on; rotates to `perf.1.jsonl` |
| `workspace/.pocket/changelog.md` | Release notes the app built for `read_changelog` |
| `workspace/.pocket/memory-inbox.jsonl` | Facts the agent asked to remember, not yet drained |
| `workspace/.pocket/improvement-inbox.jsonl` | `propose_improvement` proposals the guest queued for the app |
| `workspace/.pocket/improvement-commands.jsonl` | `resolve_improvement` commands the guest queued for the app to apply |
| `workspace/.pocket/gate-<token>.json` | Per-harness-build approval gate URL and session token, passed to the guest as `POCKET_GATE_FILE`; deleted on dispose |
| `workspace/.pocket/dictation/` | Local WAV takes the composer records for on-device Whisper transcription; deleted after transcription |
| `workspace/.pocket/docs.md` | The bundled handbook copied from `assets/agent_docs.md` |
| guest `~/.pi/agent/mcp.json` | The MCP servers Pi reads once per process, with loopback URLs |
| guest `~/.pi/agent/models.json` | Provider routes, including the loopback provider URL |
| guest `~/.pi/agent/AGENTS.md` | The app's operating rules, plus rendered memory when memory is on |
| guest `~/.pi/agent/skills/pocket/` | The enabled `SKILL.md` files |
| guest `~/.pi/agent/extensions/` | The generated Pi extensions |
| guest `/workspace/.pocket/` | The guest view of the host workspace files above |

The rootfs is disposable; a runtime reinstall wipes the guest files and the next
harness build writes them again. The workspace is the persistent half. App
support is the only place settings, memory, skills and the transcript live.

### A final rule

Do not paste a provider key, Nango key, GitHub token, keystore path or session
token into a bug report. The loopback tokens in the guest are per-launch and
worthless, but the app-held credentials are not. If a log line contains one,
redact it before sharing.
