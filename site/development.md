# Development and testing

This chapter is for working on the app itself: the toolchain, the runtime
payload that makes a build functional, the layout of the repository, the shell,
the settings that decide whether anything works, the test suite, CI, and where
to add the pieces people usually add next.

The code is the source of truth. If a detail here disagrees with
`lib/`, `test/`, `tool/` or `.github/workflows/`, trust those and fix this page.

## Toolchain

Pocket Assistant targets one platform and one ABI. The versions are not
suggestions: the runtime payload is built for arm64 Android 17, and the CI image
uses the same Flutter and Java as the workspace.

| Piece | Version | Notes |
|---|---|---|
| Flutter | 3.47.2 (stable) | `flutter --version` should print this before you report a bug |
| Dart | 3.13.2 | Ships with Flutter 3.47.2; `pubspec.yaml` requires `^3.13.2` |
| Java | 17 | `sourceCompatibility` and `jvmTarget` are 17 in `android/app/build.gradle.kts` |
| Android SDK platform | 37 | `compileSdk`, `targetSdk` and `minSdk` are all 37 |
| Android NDK | 28.2.13676358 | The NDK Flutter 3.47.2 expects; `build.gradle.kts` uses `flutter.ndkVersion` |
| Device ABI | arm64-v8a | The shipped PRoot, loaders and Pi are AArch64; there is no 32-bit payload |

`minSdk = 37` means only Android 17 devices install the app. That is deliberate:
the runtime depends on 16 KB page support and there are no compatibility
branches for older releases. The iOS project is kept in-tree but is not built;
CI spends no macOS minutes on it.

Install the Flutter SDK first, then the Android packages:

```sh
sdkmanager "platforms;android-37.0" "ndk;28.2.13676358"
```

Gradle looks for `platforms/android-37`, while some SDK managers install
`platforms/android-37.0`. If the build cannot find the platform:

```sh
ln -s "$ANDROID_SDK_ROOT/platforms/android-37.0" "$ANDROID_SDK_ROOT/platforms/android-37"
```

`android/local.properties` tells Gradle where Flutter and the SDK are. It is
gitignored, so every checkout sets it once:

```properties
sdk.dir=/path/to/android-sdk
flutter.sdk=/path/to/flutter
```

Export the same locations for command-line builds. The exact prefix depends on
where the SDK lives; the tools are `flutter`, `adb`, `sdkmanager` and `java`.

```sh
export ANDROID_SDK_ROOT="$HOME/Android/Sdk"
export ANDROID_HOME="$ANDROID_SDK_ROOT"
export JAVA_HOME="$(dirname "$(dirname "$(readlink -f "$(which java)")")")"
export PATH="$HOME/flutter/bin:$ANDROID_SDK_ROOT/platform-tools:$ANDROID_SDK_ROOT/cmdline-tools/latest/bin:$JAVA_HOME/bin:$PATH"
```

Check before building:

```sh
flutter --version     # Flutter 3.47.2 • Dart 3.13.2
java -version         # openjdk 17
sdkmanager --list_installed | grep -E 'platforms;android-37|ndk;28.2.13676358'
```

### The commands

```sh
flutter pub get
flutter analyze --fatal-infos
flutter test
flutter build apk --debug
bash tool/build_agent_docs.sh   # after editing site/
```

| Command | What it does | Gate |
|---|---|---|
| `flutter pub get` | Resolves the locked dependencies | Needed before anything else |
| `flutter analyze --fatal-infos` | Static analysis; **infos are fatal** | CI fails on an unused import or a lint info |
| `flutter test` | Runs the suite with no phone and no runtime | CI fails on any test |
| `flutter build apk --debug` | Produces `build/app/outputs/flutter-apk/app-debug.apk` | Proves the Android build, not the payload |
| `bash tool/build_agent_docs.sh` | Concatenates the site chapters into `assets/agent_docs.md` | Only needed after editing `site/`; the app bundles the result |

Run one file or one test while iterating:

```sh
flutter test test/rpc_harness_test.dart
flutter test --plain-name "a rejected prompt response fails the turn with its error"
```

A local debug build is the normal loop. The signed release build is a manual
workflow, not something a checkout does by accident; see
[Releases and updates](releases.md).

### Debug builds

A debug build carries `applicationIdSuffix = ".debug"` and the label
"Pocket Assistant Debug". Its version name ends in `-debug`, it skips the
GitHub updater (a release APK has a different package and signature), and it
has its own data directory, runtime and provider key. It can be installed
beside the release app:

```sh
flutter build apk --debug --target-platform android-arm64
adb install -r build/app/outputs/flutter-apk/app-debug.apk
```

## The runtime payload is the trap

The agent does not live in the APK's Dart code. It lives in PRoot, a glibc
Ubuntu rootfs, and a single-file Pi binary. Those are about 150 MB of
third-party ELF files, and both places they land are gitignored:

| Path | Contents | Git |
|---|---|---|
| `android/app/src/main/jniLibs/arm64-v8a/` | `libproot.so`, `libproot-loader.so`, `libtalloc.so`, `libandroid-shmem.so` | Ignored |
| `android/app/src/main/assets/runtime/` | `rootfs.bin`, `pi`; release assets are `runtime-v<tag>.tar.gz` plus `runtime.json`, never in the release APK | Ignored |

A plain `flutter build apk` still succeeds, installs and launches. Chat then
shows **runtime not installed** and answers through `FakeHarness`; the
`HarnessChoice.reason` is visible under the transcript. That is deliberate: a
fake that looks real would be the worst outcome available.

### Fetch, bundle, verify

To build an APK that can actually run Pi:

```sh
bash ./tool/fetch_runtime.sh /tmp/rt
bash ./tool/bundle_runtime.sh /tmp/rt
flutter build apk --debug
```

`fetch_runtime.sh` downloads the pinned rootfs and Pi, resolves the proot
packages from the termux index, checks every checksum it has, retargets proot's
`DT_NEEDED`, rewrites its RUNPATH, and verifies the 16 KB `PT_LOAD` alignment.
`bundle_runtime.sh` moves the result into the two Android destinations, then
calls `tool/verify_runtime.sh` on the shipped jniLibs. Release builds then run
`runtime_archive.sh` with `RELEASE_TAG`, which packs `assets/runtime` into
`dist/runtime-v<tag>.tar.gz`, writes the `runtime.json` sidecar (`url`,
`sha256`, `size`, `pins`) that the APK ships as `assets/runtime.json`, and
deletes the bundled directory before `flutter build apk` runs.

The payload is identified by the first 12 characters of `sha256(pins.json)`,
not by the tar's own hash, because gzip output is not byte-reproducible. The first release with those pins
owns the tar; every later release with the same pins copies that release's
sidecar and uploads nothing, so `assets/runtime.json` always points at the
release that has the payload. A stable reuses only a stable owner; a
pre-release prefers one and otherwise falls back to the newest pre-release that
has it. A local build keeps `assets/runtime` and installs from it without a
download.

| Script | Job |
|---|---|
| `tool/fetch_runtime.sh /tmp/rt` | Download, checksum, patch and assemble into a scratch directory |
| `tool/bundle_runtime.sh /tmp/rt` | Copy into `jniLibs` and `assets/runtime`; rewrite symlinks and materialise hard links; call verify |
| `tool/verify_runtime.sh` | Check the bundled ELFs: AArch64, every `DT_NEEDED` resolvable, 16 KB `PT_LOAD` minimum |
| `tool/runtime_archive.sh` | Pack `assets/runtime` into `dist/runtime-v<tag>.tar.gz` + `runtime.json`, reuse an older owner when the pins match, leave only `assets/runtime.json` |
| `tool/runtime_archive_test.sh` | Dry-run the owner walk against a local fake release host |

Prerequisites for the fetch step:

```sh
# Debian/Ubuntu
sudo apt-get install -y python3 patchelf binutils dpkg curl tar

# or, where dpkg is unavailable, bsdtar is the fallback for .deb files
```

`python3` parses `runtime/pins.json`; `patchelf` retargets proot's
`libtalloc.so.2` to `libtalloc.so`; `readelf` is from `binutils`; `dpkg-deb`
or `bsdtar` reads the termux `.deb` archives; `sha256sum` (or `shasum`) checks
the downloads. The fetch script reuses a complete artifact already in the output
directory, so a cached `/tmp/rt` saves the download. Clear it after editing
`runtime/pins.json`.

### What goes where, and why

Android only executes files from `nativeLibraryDir`, and only files installed as
`jniLibs/*.so`. Everything else is copied out of assets on first run.

| Piece | Destination | Why |
|---|---|---|
| proot | `jniLibs/arm64-v8a/libproot.so` | A program named like a library, because that is the only executable location |
| PRoot loader | `libproot-loader.so` | PRoot execs it; same rule |
| libtalloc | `libtalloc.so` | proot's `DT_NEEDED` is retargeted to this name because jniLibs only packages `.so` |
| libandroid-shmem | `libandroid-shmem.so` | proot's second `DT_NEEDED`; shm emulation on Android |
| rootfs | `assets/runtime/rootfs.bin` | Copied out and extracted with the platform `tar` on first run |
| Pi | `assets/runtime/pi` | Copied into the rootfs and chmod-ed; PRoot's loader execs it |
| adb | `jniLibs/arm64-v8a/libadb.so` | Developer Tools shell bridge; `tool/bundle_adb.sh` copies the client and its `.so` libraries |

`loader32` is intentionally not shipped. It is a 32-bit ARM ELF and belongs in
`armeabi-v7a`; the rootfs and Pi are arm64, and a 32-bit `.so` in `arm64-v8a`
only makes an ABI mismatch look valid.

### The rules that are load-bearing

Each of these was a device failure:

- `useLegacyPackaging = true` and `keepDebugSymbols` in
  `android/app/build.gradle.kts`. Without legacy packaging, jniLibs stay
  compressed in the APK, `nativeLibraryDir` is empty, and there is no PRoot to
  execute.
- `androidResources.noCompress += listOf("bin", "pi", "gz")`. aapt2 otherwise
  decompresses and renames the rootfs archive.
- Hard links are materialised before tarring. Android denies `link()` inside
  app data, so the rootfs cannot contain real hard links; the bundle replaces
  each one with a copy. Do not hand-build this tar with a host tool.
- Absolute symlinks rewritten relative to the rootfs root, plus the escape
  guard. toybox `tar` rejects absolute or escaping symlinks; an Ubuntu rootfs is
  full of them.
- proot's `DT_NEEDED` retargeted to `libtalloc.so`, and `libandroid-shmem`
  beside it. The termux build points at a prefix that does not exist in this app.

At runtime, `ProotRuntime.environment` supplies `PROOT_LOADER`,
`LD_LIBRARY_PATH`, `PROOT_TMP_DIR`, `HOME` and a guest `PATH`. Without the
PATH, the runtime starts and every command inside says `not found`.

### The APK check

The build succeeding proves nothing about the payload. Check what the APK
actually carries:

```sh
unzip -l build/app/outputs/flutter-apk/app-debug.apk | \
  grep -E 'lib/arm64-v8a/(libproot|libproot-loader|libtalloc|libandroid-shmem)|assets/runtime/(rootfs.bin|pi)'
```

You should see all six entries. CI runs the same assertion; see below. A release
APK carries the four jniLibs, the bundled adb client (`libadb.so` and its
libraries) and `assets/runtime.json`, and no `assets/runtime/`.

On device, install the payload from Settings → About → **Runtime**. The
installer wipes a partial rootfs before extracting, so a failed attempt can be
retried without clearing app data. It writes DNS, copies Pi, and smoke-tests
`pi --version` through PRoot before reporting success.

## Repository layout

| Path | What it owns |
|---|---|
| `lib/agent/` | The `AgentHarness` seam, `RpcHarness`, conversation model, persisted transcript, worker pool and warm workers, foreground-service bridge |
| `lib/approvals/` | App-side approval gate: loopback server, policy rules, tool-less reviewer, card queue and remembered-rules store |
| `lib/runtime/` | Runtime layout and readiness, installer, PRoot argv/env, DNS, Pi config and context, the credential proxy and the app-wide provider proxy |
| `lib/a2ui/` | The Pocket Home catalog, the board reader, the surface host, the hidden preview |
| `lib/proactive/` | Day context (calendar, weather), the proactive store, runner and controller |
| `lib/improvement/` | The improvement profile: digest, inbox proposals, auto-apply, provenance and staged approvals |
| `lib/tasks/` | Task model, store, controller, planner, runner, model client and task commands |
| `lib/background/` | WorkManager entry points and schedules for proactive and improvement runs |
| `lib/devtools/` | Developer Tools settings, the adb bridge, remote adb relay and device-tools screen |
| `lib/pocketd/` | The loopback device API and its executor; the guest and a desktop agent call it |
| `lib/dictation/` | Composer recorder, local Whisper transcription and mic control |
| `lib/report/` | Bug-report queue, GitHub submission and the report screen |
| `lib/audit/`, `lib/perf/` | The redacted call audit log and perf log |
| `lib/screens/` | Home, Chat, Tasks, Proactivity, Settings, Permissions, Providers, Connectors, Memory, Skills |
| `lib/widgets/` | Shared widgets, including the approval card (`lib/widgets/approval_card.dart`) above the Chat composer |
| `lib/settings/` | Provider, model, task/review model selection, the Keystore-held key, the live model catalogue, release channel |
| `lib/memory/` | The canonical memory store and the inbox drain |
| `lib/skills/` | The bundled/custom skill catalogue and the enabled set |
| `lib/connectors/` | Nango, agent MCP, the MCP proxy, git/gh access and proxies, connector settings |
| `lib/update/` | The GitHub Releases updater, release channel, manifest, release notes and history cache |
| `android/` | Kotlin: runtime and update channels, permissions, approval notifications and taps in `android/app/src/main/kotlin/app/pocketassistant/ApprovalChannel.kt`, the foreground service, asset plumbing |
| `tool/` | `fetch_runtime.sh`, `bundle_runtime.sh`, `verify_runtime.sh`, `fetch_adb.sh`, `bundle_adb.sh`, `runtime_archive.sh`, `release_assets.sh`, `build_agent_docs.sh`, smoke helpers |
| `runtime/` | `pins.json` and the runtime README; no binaries |
| `docs/` | Design notes and decisions: `APPROVALS.md`, `ARCHITECTURE.md`, `DICTATION.md`, `GH_CLI.md`, `HARNESS_COST.md`, `HOME_A2UI.md`, `OPTIMIZE.md`, `PROACTIVE.md`, `SKILLS_MEMORY.md`, `VIDEO.md` |
| `site/` | This handbook: Docsify pages, sidebar and `.nojekyll` |

Other useful files: `test/` for the suite, `assets/agent_docs.md` for the
agent's bundled copy of this handbook, `pubspec.yaml` for dependencies and the
version, and `AGENTS.md` for the repo-specific traps.

## The app shell

### The screens

| Screen | Contract |
|---|---|
| **Home** | The agent's A2UI board with the Pocket catalog. The app supplies the frame, empty state, composing state and action bridge. The date in the empty state is the app's; every card on a board is the agent's |
| **Chat** | One persistent session: a status line while Pi works, then the final answer. No tool cards, ever; the app-owned approval card sits above the composer when a task call waits. Chat is read-only and dispatches consequential work with `create_task`. Home actions arrive as visible user turns; the composer is inert while a turn is in flight |
| **Tasks** | The agent files tasks; subagents run up to the pool size (two), queue the rest and report back. A task subagent gets `bash`, `edit` and `write` behind the approval card; a waiting task shows **Waiting** with **Stop**. The user can file a task, start a queued one, clear finished tasks and ask Chief to review a task in Chat; the agent can also cancel, delete and retask through task commands |
| **Proactivity** | The loop's controls: enabled, interval chips, per-weekday off hours, city, °C/°F, calendar permission, last outcome, **Run now** |
| **Settings → Providers** | Provider list and model picker. Choosing a provider starts its model fetch; the key stays on the Settings screen |
| **Settings** | Provider, Chat model, Task model, Review model, key, version, update channel, updates, report a bug, runtime install. The key is written only to secure storage. A **Developer** section (Developer tools and Device tools) appears when the build sets `DEVTOOLS=true` or is a debug build |
| **Settings → Permissions** | Lists the scoped `Always allow` rules from app-support `permissions.json`; deleting one makes matching calls ask again |
| **Drawer pages** | Memory, Skills, Proactivity, Connectors and Settings, all real screens. The drawer has no Schedules or About page |

Improvement has no drawer screen or settings row: its proposals are `[improvement]`
handoffs in Chat and are approved, rejected or undone there by id.

The app is one `Scaffold` with a custom `TabStack` (three kept-alive tabs
with a short cross-slide); there is no route table and no per-screen navigation
stack beyond the drawer's `Navigator.push`. If a new top-level tab is ever
needed, it belongs in `BottomBar` and the stack; a new settings-like page
belongs behind the drawer.



`lib/app.dart` is the whole shell. There is no router, no DI container and no
state management beyond `ChangeNotifier`.

```text
PocketAssistantApp
  └── Shell
        ├── AppDrawer          Memory · Skills · Proactivity · Connectors · Settings
        └── Stack
              ├── HomePreviewSurface   hidden, painted, 1% opacity
              └── Column
                    ├── TabStack       Home · Chat · Tasks (cross-slide)
                    ├── UpdateBanner   Home only
                    ├── ComposerUpdatePill  above Chat and Tasks composers
                    └── BottomBar      Home · Chat · Tasks
```

| Piece | Behaviour |
|---|---|
| `TabStack` | Keeps all three tabs alive (`Offstage`/`IgnorePointer`) and cross-slides the leaving and arriving pages over 280 ms. Switching tabs does not dispose Chat, so the session and its transcript survive |
| Hidden preview | A second copy of Home behind the opaque stack, at 1% opacity. Offstage tabs are unpainted, so the real Home cannot be screenshotted while Chat is open; this copy can |
| Home polling | Every two seconds, `HomeController.reloadIfChanged()` re-reads `workspace/.pocket/home.json`; a new board repaints and the preview is rewritten |
| Home reload on tab | Selecting Home calls `home.load()`, so a board written during Chat is visible on return |
| `ProactiveController` | Owns the due check and shares the background worker pool with tasks and reviews. Its origin stays read-only and the approval gate blocks consequential calls. Cold runs use the `pocket-proactive` session; warm runs lease a worker, and each worker run starts a fresh session in the same process. Runs on launch, resume, a 15-minute timer, WorkManager and **Run now** |
| Approval card | `lib/widgets/approval_card.dart` is rendered by Chat above the composer from `ApprovalController` (FIFO queue); it is app-owned and is not a Home `QuestionCard`. Settings → Permissions is opened from Settings, not the drawer |
| Drawer | The user's authority. The app chrome and the agent's stores are separate |

### Attachments

Chat has a multi-line composer (up to six lines). Return inserts a newline; the
send button is the only send path. The plus button opens a sheet with **Take
photo**, **Photo library** and **Choose file**.

- `ComposerPicker` is the seam over `image_picker` and `file_picker`; widget
  tests inject a fake, so no test opens a camera.
- `AttachmentIntake` copies each pick into
  `workspace/.pocket/attachments/`, the host side of the `/workspace` bind
  mount. Pi cannot read a picker's cache path, and the OS can purge it.
- Names are basenamed and sanitised; a microsecond stamp plus a collision loop
  keeps two picks with the same name apart.
- Limits are 25 MB per file, 10 files per message and 50 MB per message. The
  copy is asynchronous; a rejected file is deleted instead of left as an orphan.
- The prompt keeps the user's words first, then lists
  `Attached files (open them with the read tool):` and one guest path per file.
  It deliberately avoids `@path`: Pi may inline a referenced file, and a large
  image would poison the context.
- `ChatMessage` and `chat.json` carry the attachments; transcripts written
  before the feature still load. Images show a thumbnail, other files a name.
- Android declares the camera intent in `<queries>` and requests
  `RECORD_AUDIO` for composer dictation in Chat and Tasks: it records a local
  WAV that whisper.cpp transcribes inside the runtime, and the audio never
  leaves the phone. iOS has camera and photo library usage descriptions.

Provider and connector processes are app-owned, not screen-owned:

| Proxy | Lifetime | What the guest sees |
|---|---|---|
| `ProviderProxy` | One per app, borrowed by every harness build (Chat, task workers, proactive, review, improvement) | A loopback base URL; the placeholder key |
| `GitHubProxy` | Started and stopped with a harness that opted in | Loopback git and API hosts, a per-launch token and a certificate |
| `McpProxy` | One per MCP server, for the life of the `AgentMcp` that wrote `mcp.json` | A loopback URL; never the Nango session token |

Every harness build borrows the one app-wide proxy instead of starting its own,
so a short-lived run cannot leave another harness pointing at a dead port. That
distinction is load-bearing and has its own failure in
[Troubleshooting](troubleshooting.md#pi-process-errors-and-econnrefused).

Home actions route through `Shell._onHomeAction` into `ChatScreenState.ask`:
`context.prompt` becomes a visible user turn. `dismiss_home` is the exception;
it clears the board and snoozes the proactive loop without waking the model.

## Settings and providers

Settings → Provider is the first screen that matters. Nothing else works until a
provider, a model and a key are chosen.

| Field | Where it lives | Notes |
|---|---|---|
| Provider id | `provider.json` | One of the built-in catalogue entries |
| Model | `provider.json` | The model **id** the provider expects, not the display name |
| Base URL | `provider.json` | Fixed by the provider catalogue; used for the live model list and the proxy upstream |
| API key | `flutter_secure_storage` only | Never written to `provider.json`, never put in argv |
| Fetched models | `provider.json` | Cached with `modelsFetchedAt`; a failed fetch is kept as `lastFetchError` |

The built-in providers in `lib/settings/app_settings.dart` are:

| Provider | Id | Model list |
|---|---|---|
| OpenCode Go | `opencode-go` | Fetched live from `baseUrl/models` |
| OpenCode Zen | `opencode` | Fetched live from `baseUrl/models` |
| Anthropic | `anthropic` | Hardcoded model ids |
| OpenAI | `openai` | Hardcoded model ids |
| Google | `google` | Hardcoded model ids |
| OpenRouter | `openrouter` | Hardcoded model ids |
| Radius | `radius` | Hardcoded model ids |

For OpenCode Go and Zen, the list is fetched from the provider's
OpenAI-compatible `/models` endpoint with the stored key. Nothing is hardcoded
there: a copied list is wrong the week after it is written, and a wrong model id
fails at the first request. `ModelCatalog` keeps chat models only, sorts by
display name, and refuses an empty id. Saving a key fetches the list as the proof
the key works. The app does not auto-pick a model for a fetched list; choosing
one is the user's decision.

The key is read at load to set `hasKey`, when a harness is built, and when a
model list is fetched. It never enters the guest: for providers with a base URL, Pi gets a loopback proxy
URL and a placeholder; the real `Authorization` header is added as the request
leaves the app. Providers Pi talks to directly get their key through the
environment variable Pi expects, because there is no proxy for them.

The About section of Settings is app state:

- **Version** comes from `lib/app_version.dart`, not from the platform.
- **Update channel** switches Stable and Pre-release when an updater exists.
- **Updates** drives `Updater`; a release is downloaded only after a tap.
- **Report a bug** opens the GitHub report screen.
- **Runtime** reports `RuntimeLayout.isReady` and runs the installer.

Settings also has Task model and Review model choosers under Provider. Both are
saved in `provider.json`; an empty value means "same as Chat", the fallback
for a task subagent and for the model that chooses a review's read-only tools.

Changing provider, model or key rebuilds the harness on the next resolution.
Chat listens to `AppSettings` and re-resolves without an app restart. Installing
the runtime calls `runtimeChanged()` for the same reason.

## Tests

The suite needs no device, no runtime and no network. That is the point: the
device path is tested on a phone, and the app logic is tested here. Do not
quote a test count in docs; run `flutter test` for the current count.

```sh
flutter test
flutter test test/rpc_harness_test.dart
flutter test --plain-name "a rejected prompt response fails the turn with its error"
```

### The patterns

Widget tests inject everything the app would get from a plugin host:

```dart
final settings = AppSettings(
  dataDir: Directory.systemTemp.createTempSync('pocket-chat-'),
);

await tester.pumpWidget(MaterialApp(
  home: ChatScreen(
    settings: settings,
    harness: FakeHarness(),
  ),
));
```

- For the shell, use `PocketAssistantApp(settingsOverride: settings)`. That
  skips `getApplicationSupportDirectory`, the updater and secure storage.
- For a single screen, pass an injected harness and a temp `dataDir`. Do not
  call `AppSettings.load()` in a widget test; it reaches secure storage. Set the
  fields you need directly.
- Runtime, store, proxy and updater tests use `Directory.systemTemp.createTempSync`
  with a teardown. They do not need a phone.
- `RpcHarness` is tested with a shell script as the fake Pi. The script prints
  JSONL records, reads stdin, and exits on cue. No Pi binary is needed.
- A fake harness implements the four `AgentEvent` cases; there is no mocking
  package.

### Representative test files

| File | Covers |
|---|---|
| `test/app_test.dart` | Three tabs, the drawer, swipes, keyboard overflow, empty states |
| `test/chat_test.dart` | A turn from user line to status line to answer; failed turns; the composer |
| `test/chat_store_test.dart`, `test/conversation_test.dart` | Transcript persistence, attachments, retry, app posts and handoff prompts |
| `test/rpc_harness_test.dart` | Two turns on one stdout, rejected prompts, `message_end` errors, aborts, process exit, timeouts, stderr tail |
| `test/harness_factory_test.dart` | The tool allowlist, provider environment, missing key, missing model |
| `test/worker_pool_test.dart`, `test/worker_concurrency_test.dart` | Pool capacity and queueing, concurrent tasks/reviews, Chat never waiting on a worker |
| `test/task_controller_test.dart`, `test/task_runner_test.dart`, `test/task_store_test.dart` | Task lifecycle, commands, planning, review scheduling, store bounds |
| `test/runtime_layout_test.dart`, `test/runtime_dns_test.dart` | Paths, `isReady`, the PRoot argv and environment; `resolv.conf` writing |
| `test/provider_proxy_test.dart`, `test/credential_proxy_test.dart` | One shared proxy; the key is added on the way out |
| `test/agent_mcp_test.dart`, `test/mcp_proxy_test.dart`, `test/nango_client_test.dart` | Sessions, tool ranking, `mcp.json`, URL normalisation, forwarding |
| `test/home_controller_test.dart`, `test/pocket_catalog_test.dart`, `test/home_preview_test.dart` | Board bounds and id pinning, catalog rendering, preview capture |
| `test/proactive_test.dart` | Signals, budgets, quiet hours, the day snapshot |
| `test/memory_store_test.dart`, `test/skill_store_test.dart`, `test/pi_context_test.dart` | Stores, the generated `AGENTS.md`, system skills, extensions |
| `test/updater_test.dart`, `test/release_channel_test.dart`, `test/update_pill_test.dart` | Manifest validation, download checks, pre-release tag resolution, the update pill |
| `test/release_notes_test.dart`, `test/release_history_test.dart` | The once-per-version changelog and the agent's release-history cache |
| `test/github_proxy_test.dart`, `test/apt_proxy_test.dart` | The git/API proxy and the package proxy |

Improvement rules have their own coverage under `test/`: the bounded digest,
read-only boundaries, auto-apply versus staged inbox decisions, provenance and
undo, and Chat-only resolution. Approval rules, the gate, reviewer, card queue,
remembered rules and notification wiring have their own files:
`test/approval_policy_test.dart`, `test/approval_gate_test.dart`,
`test/approval_reviewer_test.dart`, `test/approval_controller_test.dart`,
`test/approval_card_test.dart`, `test/approval_wiring_test.dart`,
`test/permission_store_test.dart` and `test/permissions_screen_test.dart`.

If you change a public behaviour, change the test that already covers it. If
there is no test, add one in `test/<area>_test.dart`; CI picks it up by filename
and needs no registration.

## CI

`.github/workflows/ci.yml` runs on every push to `main`, every pull request
and manual dispatch. The order is the whole point:

```text
checkout → Java 17 → Flutter 3.47.2 → pub get
         → apt: patchelf, binutils
         → cache /tmp/rt (keyed on runtime/pins.json)
         → fetch_runtime.sh → bundle_runtime.sh
         → flutter analyze --fatal-infos
         → flutter test
         → runtime_archive_test.sh (runtime owner walk)
         → flutter build apk --debug
         → assert the APK carries the payload
         → upload the debug APK
```

The job has a 45-minute timeout; `flutter test` is capped at 20 minutes and
`flutter build apk --debug` at 30 minutes, so a hang fails visibly.

Why fetch before analyze and build: a fresh checkout has no runtime payload.
Without it the APK still builds and launches, and then fails the first time it
tries to exec PRoot. That is exactly the failure the job exists to prevent, so
CI builds the same functional payload a device installs.

The payload assertion is a `unzip -l` loop over six paths:

```text
lib/arm64-v8a/libproot.so
lib/arm64-v8a/libproot-loader.so
lib/arm64-v8a/libtalloc.so
lib/arm64-v8a/libandroid-shmem.so
assets/runtime/rootfs.bin
assets/runtime/pi
```

Any missing path fails the job before the APK is uploaded. The artifact is named
`app-debug-apk`.

The workflows that make releases or publish the handbook:

| Workflow | Trigger | What it does | Creates a release? |
|---|---|---|---|
| `.github/workflows/ci.yml` | Push to `main`, pull request, manual | Analyze, `flutter test`, runtime owner-walk test, debug APK build and payload assertion, upload debug APK | No |
| `.github/workflows/pre-release.yml` | Push to `main` that touches code (ignores `site/**`, `docs/**`, `*.md`) or manual | Numbers `v<base>-pre+<n>` from existing tags; fetches runtime and adb, picks runtime payload owner, restores signing key, builds signed arm64 APK with `DEVTOOLS=true`, verifies signature, writes notes since the last stable, uploads payload then updater assets | Yes — creates or edits the prerelease `v<base>-pre+<n>` |
| `.github/workflows/release-build.yml` | `workflow_dispatch` with `tag` and optional `code` | Fetches runtime and adb, picks runtime payload owner, restores signing key, builds signed arm64 APK with `DEVTOOLS=true`, verifies signature, writes notes from `git log` since the last stable, uploads payload then updater assets | Yes — creates the stable release if missing, then edits its notes |
| `.github/workflows/release-assets.yml` | `workflow_dispatch` with `apk_url`, `tag`, `version_code`, `version_name` | The older alternative: downloads an already-built APK and attaches `version.json` and `pocket-assistant.apk` | No — requires the release to exist |
| `.github/workflows/pages.yml` | Push to `main` touching `site/**` or manual | Deploys `site/` to GitHub Pages | No |

Stable releases are dispatched manually; pre-releases are automatic. Both
`pre-release.yml` and `release-build.yml` create their own release/tag when
missing and attach the runtime payload only when that release owns the pins. The
full version and asset contract is in [Releases and updates](releases.md).

## Adding things

### A catalog component

Home may only use the Pocket catalog. A new component is a deliberate vocabulary
change, not a one-off widget.

1. Add a `ComponentImplementation` in `lib/a2ui/pocket_catalog.dart`: a schema
   built with `json_schema_builder`, then a builder that renders with `Pd`
   tokens. Do not accept a raw colour, font, radius or pixel size.
2. Register it in the `components` list in `pocketCatalog()`.
3. Update the `_instructions` string in the same file and the `home-layout` /
   `home-design` system skills in `lib/skills/skill_store.dart`, because those
   are what the model reads.
4. Update the catalog table in [Home and A2UI](home.md).
5. Add a rendering or schema test in `test/pocket_catalog_test.dart`.

A component the agent cannot discover is dead weight. The instructions and the
skill bodies are part of the feature.

### A Pi extension

Extensions are small TypeScript files written into the guest at every harness
build. They are how `render_home`, `read_day`, `preview_home`, `read_docs`,
`remember` and `recall` exist.

1. Add the source as a `const ...Source = r'''...'''` string in
   `lib/runtime/pi_context.dart`.
2. Write it in `PiContextWriter.write()` (or a helper it calls) to
   `<rootfs>/root/.pi/agent/extensions/<name>.ts`.
3. If it registers a tool, add that tool to the `--tools` allowlist in
   `buildPiArgs` in `lib/agent/harness_factory.dart`. An extension tool not in
   the allowlist is registered but disabled.
4. Follow the existing shape: `export default function (pi: ExtensionAPI)`,
   `pi.registerTool`, `Type.Object` parameters, a short label and description.
5. Test the file is written and contains the tool name in
   `test/pi_context_test.dart`, and the allowlist in
   `test/harness_factory_test.dart`.

Guest files written by the app belong under `/workspace/.pocket/` (the guest
view of the host `workspace`) or `/root/.pi/agent/` (Pi's own config). The
workspace survives a runtime reinstall; the rootfs does not, and the next build
writes the generated files again.

### A system skill

A system skill is always written to the guest and never appears as a switch in
the Skills screen. The Home design contract is the reason the concept exists.

1. Add a `Skill` to `bundledSkills` in `lib/skills/skill_store.dart`.
2. Set `system: true`, `bundled: true`, `defaultEnabled: true`, a lowercase
   hyphenated `id`, a routing-oriented `description` (it decides whether the
   body is loaded), and the Markdown `body`.
3. No UI change is needed; `enabledSkills` includes every system skill.
4. Test it is written even when toggled off in `test/skill_store_test.dart`, and
   that it reaches `SKILL.md` in `test/pi_context_test.dart`.

Skills are native Pi skills: one directory with `SKILL.md` per enabled skill
under `~/.pi/agent/skills/pocket/`. The app clears only that directory, then
copies the enabled set.

### A connector

Connectors turn Nango integrations into agent tools. The path is:

```text
Nango catalog → connection → AgentMcp session → mcp.json → Pi (codemode)
                                      └── McpProxy → Nango MCP server
```

1. The Nango side lives in `lib/connectors/nango_client.dart`: connections,
   catalog, integration tools, connection tokens, agent sessions and connect
   sessions.
2. `AgentMcp` in `lib/connectors/agent_mcp.dart` mints one session per
   connection, ranks and pins every tool, probes the URL, starts an
   `McpProxy`, and writes `mcp.json`. A server that fails the probe is omitted
   rather than written and failing at turn time.
3. The guest entry is `exposure: codemode`, because `codemode.mode` is
   `only`. `direct` would declare tools the mode then hides.
4. `McpProxy` in `lib/connectors/mcp_proxy.dart` is the loopback reverse proxy;
   it adds the session token and makes the upstream call.
5. The UI is `lib/screens/connectors_screen.dart` and
   `catalog_screen.dart`. The Nango key is Keystore-only; the guest never gets
   it or a session token.
6. Tests: `test/nango_client_test.dart`, `test/agent_mcp_test.dart`,
   `test/mcp_proxy_test.dart`, `test/connector_settings_test.dart` and the screen
   test.

The full connector contract, including the four Nango API quirks, is in
[Connectors and MCP](connectors.md).

### A store schema change (there are no migrations)

There is no migration framework, no codegen and no backend. The stores are JSON
files in the app support directory, written atomically with a temp file and a
rename. `load()` treats a corrupt or missing file as empty/defaults rather than
refusing to start.

When a store shape changes:

- Add fields in a way an older file can omit. Read with a default, and do not
  require the new key.
- If a key is renamed, read the old key first and write the new one on the next
  save. Do not drop the old value silently.
- Keep parsed values validated: an unknown enum value falls back to the default,
  as `ProactiveStore` and `SkillStore` already do.
- Bump the store's `revision` when the change must reach the guest; Chat
  restarts Pi before the next turn when a revision moves.
- Add a test that loads the old JSON shape and asserts the new behaviour. Old
  files live in phones; that test is the migration.

### Where the tests go

| Change | Test file |
|---|---|
| Shell, tabs, drawer, a screen | `test/app_test.dart` or `test/<screen>_test.dart` |
| Harness, RPC, allowlist | `test/rpc_harness_test.dart`, `test/harness_factory_test.dart` |
| Runtime paths, installer, DNS | `test/runtime_layout_test.dart`, `test/runtime_dns_test.dart` |
| Proxies | `test/provider_proxy_test.dart`, `test/credential_proxy_test.dart`, `test/mcp_proxy_test.dart`, `test/github_proxy_test.dart` |
| A store or guest context | `test/<store>_test.dart`, `test/pi_context_test.dart` |
| Home/A2UI | `test/home_controller_test.dart`, `test/pocket_catalog_test.dart`, `test/home_preview_test.dart` |
| Proactive | `test/proactive_test.dart` |
| Tasks, worker pool, reviews | `test/task_controller_test.dart`, `test/task_runner_test.dart`, `test/task_store_test.dart`, `test/worker_pool_test.dart`, `test/worker_concurrency_test.dart` |
| Approvals and permissions | `test/approval_policy_test.dart`, `test/approval_gate_test.dart`, `test/approval_reviewer_test.dart`, `test/approval_controller_test.dart`, `test/approval_card_test.dart`, `test/approval_wiring_test.dart`, `test/permission_store_test.dart`, `test/permissions_screen_test.dart` |
| Updates | `test/updater_test.dart`, `test/release_channel_test.dart`, `test/release_notes_test.dart`, `test/release_history_test.dart`, `test/update_pill_test.dart` |

## Agent docs

The same handbook has two readers: a person on GitHub Pages and Chief inside the
guest.

```text
site/*.md ──► GitHub Pages (Docsify)
    │
    └── tool/build_agent_docs.sh ──► assets/agent_docs.md
                                            │
                                            └── buildHarness copies it to
                                                /workspace/.pocket/docs.md
                                                    │
                                                    └── pocket-docs.ts → read_docs
```

- `site/` is a Docsify site: `index.html`, `_sidebar.md`, `README.md`,
  chapter files and `.nojekyll`. It is hosted at
  `https://pocket-assistant.github.io/pocket-assistant/`.
- `.github/workflows/pages.yml` deploys `site/` to GitHub Pages on a push to
  `main` that touches `site/**`.
- `tool/build_agent_docs.sh` concatenates `README.md` and the nine chapters
  (`agent`, `harness`, `home`, `proactive`, `improvement`, `connectors`,
  `releases`, `development`, `troubleshooting`), in a fixed order into
  `assets/agent_docs.md`, the agent's bundled copy.
  `buildHarness` copies it into the workspace before Pi starts, and
  `pocket-docs.ts` registers `read_docs`. `read_docs` lists `#`/`##`/`###` headings, returns one section
  by topic, or the whole book with `all`.
- `read_docs` is in the `--tools` allowlist in `buildPiArgs`. A new chapter that
  the agent should be able to read must be added to the bundled copy as well as
  to `site/`.

When adding a chapter:

1. Add `site/<chapter>.md` with one H1 and stable H2/H3 headings. `read_docs`
   matches the headings, so renaming one changes what the agent can find.
2. Add it to `site/_sidebar.md` and the "Start here" table in `site/README.md`.
3. Run `bash tool/build_agent_docs.sh` so `assets/agent_docs.md` includes it
   for the guest.
4. Keep secrets, tokens, keystore paths and private machine paths out of both
   copies. The guest can read the bundled copy.

## Where to go next

- [Harness, runtime and security](harness.md) for the process, the rootfs and
  the proxies.
- [Home and A2UI](home.md) for the catalog and the board.
- [Proactive Chief](proactive.md) for the day loop.
- [Connectors and MCP](connectors.md) for Nango and the MCP proxies.
- [Releases and updates](releases.md) for the signed build and the updater.
- [Troubleshooting](troubleshooting.md) when the build works and the phone does
  not.
