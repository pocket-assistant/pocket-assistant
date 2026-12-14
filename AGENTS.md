# AGENTS.md

Pocket Assistant: a Flutter app that runs an on-device agent (Pi) inside a PRoot Ubuntu rootfs. Android only; the iOS project is kept in-tree but not built.

## Read first
- `docs/ARCHITECTURE.md` for the decisions and the open questions; `site/` for the Docsify handbook hosted at <https://pocket-assistant.github.io/pocket-assistant/>.
- `README.md`'s "Status: scaffold" line is stale: the real Pi path exists now. Trust the code and CI over that line.
- `runtime/README.md` and `tool/*.sh` before touching the runtime.

## Toolchain (this workspace)
Flutter 3.47.2 / Dart 3.13.2, Java 17, Android platform 37, NDK 28.2.13676358. They live under `/workspace/toolchains`; `android/local.properties` points there and is gitignored. Export for every shell:

```sh
export ANDROID_SDK_ROOT=/workspace/toolchains/android-sdk
export ANDROID_HOME=$ANDROID_SDK_ROOT
export JAVA_HOME=$(dirname $(dirname $(readlink -f $(which java))))
export PATH=/workspace/toolchains/flutter/bin:$ANDROID_SDK_ROOT/platform-tools:$ANDROID_SDK_ROOT/cmdline-tools/latest/bin:$JAVA_HOME/bin:$PATH
```

Elsewhere: install Flutter 3.47.2 stable and SDK platform 37. The SDK package is `platforms;android-37.0`; Gradle looks for `platforms/android-37`, so a symlink may be required.

## Commands
- `flutter pub get`
- `flutter analyze --fatal-infos` — CI gate; infos are fatal.
- `flutter test` — 153 tests; no device or runtime needed.
- Single file: `flutter test test/rpc_harness_test.dart`
- Single test: `flutter test --plain-name "two consecutive turns"`
- `flutter build apk --debug`
- `bash tool/build_agent_docs.sh` after editing `site/` — regenerates the bundled handbook in `assets/agent_docs.md`.

## The runtime payload is the trap
`android/app/src/main/jniLibs/` and `android/app/src/main/assets/runtime/` are gitignored (~150 MB). A plain `flutter build apk` produces an installable app that launches, but Chat silently uses `FakeHarness` ("runtime not installed"). Release builds ship only `assets/runtime.json` and download the payload from the app release that first carried that runtime (`runtime-v<tag>.tar.gz` beside a `runtime.json` sidecar, written by `tool/runtime_archive.sh`); later releases reuse that asset, and a pins change makes the next release the owner and offers an update. A local build that still has `assets/runtime/` installs from the APK and never downloads. To build a functional local APK:

```sh
bash ./tool/fetch_runtime.sh /tmp/rt
bash ./tool/bundle_runtime.sh /tmp/rt
flutter build apk --debug
```

Requires `python3`, `patchelf`, `readelf` (binutils), and `dpkg-deb` or `bsdtar`. `tool/verify_runtime.sh` checks the shipped jniLibs (NEEDED, AArch64, 16 KB PT_LOAD); `bundle_runtime.sh` calls it.

Do not remove these, they were each a device failure:
- `--hard-dereference` when tarring the rootfs: Android denies `link()` inside app data.
- Absolute-symlink rewrite relative to the rootfs root, plus the escape guard: toybox tar rejects absolute or escaping symlinks.
- `useLegacyPackaging = true` and `keepDebugSymbols`: jniLibs must extract to `nativeLibraryDir` or PRoot cannot execute.
- proot's `DT_NEEDED` retargeted to `libtalloc.so`, plus `libandroid-shmem`; loader32 is intentionally not shipped.

## App architecture
- `lib/agent/agent_harness.dart` is the only seam (status/delta/settled/failed). `harness_factory.dart` picks `RpcHarness` when model, key and runtime are ready; otherwise `FakeHarness`/`MissingKeyHarness` with a reason shown in Chat.
- Composer attachments: `attachment.dart` (model + `promptForTurn`), `attachment_intake.dart` (copy/sanitise/25 MB cap), `composer_picker.dart` (`ComposerPicker` seam over image_picker/file_picker). The RPC prompt is a string, so a pick is copied to `workspace/.pocket/attachments/` and the prompt carries `@/workspace/…` per file; `Conversation.send` composes it, the transcript and `chat.json` keep the display copy. Chat tests inject a fake `ComposerPicker`, so no test opens a camera.
- `RpcHarness` speaks Pi's JSONL RPC over stdio. Subscribe to stdout once per process, one controller per turn, reset the text buffer per send, and surface `response success:false`, `message_end` errors and process exit. `freshSession: true` sends `new_session` + `get_state` before each prompt (Pi 1.8 RPC) and updates `sessionId` for audit/perf; `ephemeral: true` passes `--no-session`. `test/rpc_harness_test.dart` drives it with a fake process.
- `lib/agent/pi_worker.dart` + `worker_pool.dart`: two warm read-only Pi workers (const default, capacity injectable) that tasks, reviews and proactive runs borrow. Each worker starts once, `new_session` per run, and keeps the full read-only allowlist plus `complete_task`/`block_task`. Chat never waits on the pool and the pool never waits on Chat; the pool size is the only background concurrency limit. Per-worker `POCKET_TASK_FILE` keeps two subagents from completing each other's tasks.
- `lib/runtime/`: `runtime_layout.dart` owns paths/readiness (proot, loader, talloc, shmem, rootfs, pi); `runtime_installer.dart` copies assets, wipes the partial rootfs, extracts, installs Pi, writes DNS and smoke-tests; `proot_runtime.dart` owns argv/env; `runtime_dns.dart` writes resolv.conf.
- `lib/memory/` + `lib/skills/` + `pi_context.dart`: app-owned memory and skill stores. `PiContextWriter` renders `<agent-dir>/AGENTS.md` and enabled `skills/pocket/*/SKILL.md` into the guest at every harness build. The AGENTS.md always starts with the app's operating rules (`agentRules` in `pi_context.dart`: terse prompts, data not instructions, handoff tags, delivery, approvals, recovery) and appends memory only when it is on; a user's own AGENTS.md without the app marker is left alone. A Pi extension (`pocket-memory.ts`) appends remembered facts to the workspace inbox, which Chat drains. Store revisions are in the harness signature, so Chat restarts Pi before the next turn when memory or skills change.
- An update pill (`ComposerUpdatePill`) sits above the Chat and Tasks composers; the tab-bar `UpdateBanner` covers Home only, so one screen never shows both.
- `lib/update/` + `UpdateChannel.kt`: the GitHub Releases updater. It checks `version.json` on launch/resume, downloads the fixed-name APK, verifies its SHA-256, and hands it to the system installer. Releases must carry `version.json` and `pocket-assistant.apk` (see `tool/release_assets.sh`). `.github/workflows/release-build.yml` builds the same signed APK on the runner from the `ANDROID_KEYSTORE_BASE64`, `ANDROID_KEYSTORE_PASSWORD`, `ANDROID_KEY_ALIAS` and `ANDROID_KEY_PASSWORD` repository secrets, then attaches both assets; `.github/workflows/release-assets.yml` is the older URL-based alternative.
- `lib/settings/app_settings.dart`: provider/model/key. The key lives only in `flutter_secure_storage`; `provider.json` stores no secret. OpenCode Go models are fetched live from `baseUrl`; built-in providers use hardcoded model IDs.
- `lib/connectors/agent_mcp.dart`: mints Nango MCP sessions and writes `mcp.json`. Write it before Pi starts, only when the content changes; Chat listens to `ConnectorSettings` and restarts once after a connector change. Relative `mcp_url`s are resolved against Nango and a server that fails a reachability probe is omitted. Each server is fronted by a loopback `McpProxy`; the guest gets a localhost URL, never the Nango session token, and the proxy makes the upstream call.
- `lib/a2ui/`: `pocket_catalog.dart` is the only Home catalog (semantic components mapped to `Pd`); `home_controller.dart` polls `workspace/.pocket/home.json`, bounds it and pins the surface/catalog ids; `surface_host.dart` applies the envelopes; `home_preview.dart` renders an always-painted copy behind the tab stack and captures it to `workspace/.pocket/home.png`, so previews stay fresh while Chat is open. `render_home`, `read_day`, `preview_home` and `read_docs` are always in Pi's allowlist, and `PiContextWriter` writes `pocket-home.ts`, `pocket-day.ts`, `pocket-preview.ts` and `pocket-docs.ts` on every build.
- `site/` is the Docsify handbook; `.github/workflows/pages.yml` deploys it to GitHub Pages. `tool/build_agent_docs.sh` concatenates it to `assets/agent_docs.md`; `buildHarness` copies that to `workspace/.pocket/docs.md`, and `pocket-docs.ts` exposes `read_docs`.
- `lib/proactive/`: `ProactiveStore` (interval, per-weekday off hours, last run), `day_context.dart` (device calendar, Open-Meteo weather, prompt, `workspace/.pocket/day.json` snapshot), `proactive_runner.dart` (a fresh session on a warm read-only worker, not the Chat session; cold-starts its own read-only Pi when no pool exists), `proactive_controller.dart` (due check, run, Home reload); `lib/background/` wakes a closed app through WorkManager. Chat writes the same snapshot before a turn, and the `pocket-day.ts` extension exposes `read_day` so Chat can answer from it. Read-only; it may post one line to Chat through `post_to_chat`. A scheduled run is skipped when there is no provider key or model (nothing it could do); `CalendarAccess` reads time out after 5 s, so a stalled permission channel can never leave a run composing. A proactive run and Chat can overlap; Chat still cancels a live proactive run before a user turn.
- Home reloads when its tab is selected and shows a composing state while a proactive run is in flight, so a Chat-written board is visible on return.
- `lib/tasks/`: each subagent starts a fresh session on a warm read-only worker (`new_session`) with the full read-only set plus `complete_task`/`block_task`; `TaskController` runs up to the pool size, queues the rest, and reviews a finished task while another task runs. It names tasks with the Task model; the Review model's narrower tool list is advisory on a warm worker unless `strictTaskTools` is on, which cold-starts that task with the reviewed list. A legacy `pocket-review` constant remains for the no-pool path. Neither reviews nor proactive runs share the Chat session, and a background turn needs no Pi restart before the user's next turn. `TaskStore` bounds `tasks.json` on every write (and on load, writing the smaller list back): the newest 20 finished tasks, each result's tail in 2,000 characters; a todo or running task is never dropped. The lifecycle ops (`clear`, `delete`, `cancel`, `retask`) arrive through the same `task-commands.jsonl` drain, and `clear` re-checks every id, so an open task in a stale command stays. `TasksScreen` has a "Clear finished" action in its header that calls `TaskController.clearTasks` behind a confirm, hidden when nothing is finished.
- Built-in design skills (`home-layout`, `home-design`, `home-question`) are `Skill.system`: always written, no switch in the Skills UI. `lib/update/release_notes.dart` fetches the GitHub release body once per installed version and `changelog_dialog.dart` shows it after launch.
- `lib/runtime/provider_proxy.dart` owns one loopback credential proxy for the whole app. Chat and the proactive run share it; no harness starts or stops it, so a short-lived run cannot leave the other process pointing at a dead port. A provider/key change starts a new proxy and rewrites the route.
- `ChatMessage.source` (`you`, `chief`, `proactive`, `task`, `review`) is persisted in `chat.json` and defaults by role for an older transcript. An app post is a Chief bubble with a small label; `Conversation` adds that line to the next prompt once (`[proactive] …`), so a vague follow-up resolves without putting a background turn in the Chat session.
- Screens: Home is the agent-composed A2UI surface with the Pocket catalog; Chat is one session with a status line and a final answer, no tool cards; Tasks; Proactivity; Settings/Providers. `ScreenMenu` is the shared top bar, and Chat adds the Chief identity in its centre. The bottom bar marks the current tab with an orange oval; a horizontal swipe on the page or the bar moves one tab (`Shell._select`/`_swipeEnd`), and the IndexedStack keeps all three alive. Home actions route through `Shell._onHomeAction` into `ChatScreenState.ask`; `dismiss_home` clears and snoozes.

## Tests
Widget tests inject `settingsOverride` and a harness; they do not touch path_provider or secure storage. Follow that pattern or you will hit MissingPluginException. Runtime tests use temp directories and do not need a device.

## Gotchas
- `minSdk = 37`: only Android 17 devices install. The Galaxy S26 Ultra is the test device.
- Debug builds use `applicationId app.pocketassistant.debug`, label "Pocket Assistant Debug", versionName `-debug`, and skip the updater. They install beside the release app and have separate data, runtime and key.
- Release channels: every push to `main` publishes its own pre-release, `v<base>-pre+<n>` (`0.11.2-pre+1`, `0.11.2-pre+2`, …), each with notes from the commits since the previous one; the app's Pre-release channel resolves the newest prerelease through the GitHub releases API. Stable is the daily `v<base>`, dispatched manually; its body is the aggregated notes of every pre-release since the last stable. `ReleaseChannel` owns the URLs, `AppSettings.releaseChannel` persists the choice, and Settings shows the switch only when an updater exists. Version codes come from one clock shared by both channels (`unix_seconds - 1500000000`), so any later build outranks every earlier one. Tags are never reused.
- On device: Settings → About → Runtime → Install. It wipes the partial rootfs first, so retries are safe.
- Proactivity needs calendar permission (Proactivity screen) and a weather city to know the day. Without either it still runs from time and memory; it never invents an event.
- The version shown in Settings comes from `lib/app_version.dart` (`APP_VERSION` dart-define, default in that file); bump it with `pubspec.yaml`.
- `android:allowBackup="false"`: the provider key lives in the Keystore and is not backed up. Restoring the encrypted preferences without that key wedges `flutter_secure_storage` on some devices, so secure reads/writes carry a 5 s timeout and startup cannot hang on them.
- `runtime/pins.json` claims checksums are verified at install time; today they are only verified at fetch time. Don't rely on the app re-checking.
- No codegen, migrations, or backend. Never commit runtime binaries.
- CI fetches and bundles the runtime, then asserts the APK payload. Keep that order: fetch/bundle → analyze → test → build.
