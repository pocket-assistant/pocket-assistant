# AGENTS.md

Pocket Assistant is a Flutter app (Android only) that runs an on-device agent — Pi — inside a PRoot Ubuntu rootfs. Chat, Tasks, Proactivity and Home all drive that same guest; the app owns the context, the runtime and the UI. The iOS project is in-tree but never built.

## Read first

- `docs/ARCHITECTURE.md` — the decisions and the open questions.
- `site/` — the Docsify handbook, published at <https://pocket-assistant.github.io/pocket-assistant/>.
- `README.md` — the overview and the measured Status section.
- The nearest `AGENTS.md` to what you are changing. Each area has its own non-obvious rules:

| Area | Start here | Local rules |
|---|---|---|
| Harness, sessions, workers | `lib/agent/agent_harness.dart` | `lib/agent/AGENTS.md` |
| Runtime, generated agent context | `lib/runtime/runtime_layout.dart` | `lib/runtime/AGENTS.md` |
| Tasks, subagents, reviews | `lib/tasks/task_controller.dart` | `lib/tasks/AGENTS.md` |
| Proactivity | `lib/proactive/proactive_controller.dart` | `lib/proactive/AGENTS.md` |
| Approval gate, reviewer, permissions | `lib/approvals/` | `lib/approvals/AGENTS.md` |
| Improvement profile, inbox, scheduled runs | `lib/improvement/` | `site/improvement.md` (no local `AGENTS.md`) |
| Home surface, catalog | `lib/a2ui/pocket_catalog.dart` | `lib/a2ui/AGENTS.md` |
| Updater, releases, notes | `lib/update/updater.dart` | `lib/update/AGENTS.md` |
| Connectors, MCP sessions | `lib/connectors/agent_mcp.dart` | `lib/connectors/AGENTS.md` |
| Device API, adb, perfetto | `lib/devtools/devtools_controller.dart` | `lib/devtools/AGENTS.md` |
| Screens, shell, design language | `lib/app.dart` | `lib/screens/AGENTS.md` |
| Provider, model, key | `lib/settings/app_settings.dart` | `lib/settings/AGENTS.md` |
| Widget and unit tests | `test/` | `test/AGENTS.md` |
| Device shell, packaging | `android/app/build.gradle.kts` | `android/AGENTS.md` |
| Runtime scripts | `tool/fetch_runtime.sh` | `tool/AGENTS.md` |
| Handbook, published docs | `site/` | `site/AGENTS.md` |

## Toolchain (this workspace)

Flutter 3.47.2 / Dart 3.13.2, Java 17, Android platform 37, NDK 28.2.13676358, under `/workspace/toolchains`. `android/local.properties` points there and is gitignored. Export for every shell:

```sh
export ANDROID_SDK_ROOT=/workspace/toolchains/android-sdk
export ANDROID_HOME=$ANDROID_SDK_ROOT
export JAVA_HOME=$(dirname $(dirname $(readlink -f $(which java))))
export PATH=/workspace/toolchains/flutter/bin:$ANDROID_SDK_ROOT/platform-tools:$ANDROID_SDK_ROOT/cmdline-tools/latest/bin:$JAVA_HOME/bin:$PATH
```

Elsewhere: Flutter 3.47.2 stable and SDK platform 37. The SDK package is `platforms;android-37.0`; Gradle looks for `platforms/android-37`, so a symlink may be required.

## Commands

- `flutter pub get`
- `flutter analyze --fatal-infos` — the gate. Infos are fatal.
- `flutter test` — the whole suite, no device or runtime needed.
- `flutter test test/rpc_harness_test.dart`, or `flutter test --plain-name "a rejected prompt response fails the turn with its error"`.
- `flutter build apk --debug`
- `bash tool/build_agent_docs.sh` after editing `site/` — regenerates `assets/agent_docs.md`, which the guest reads as `read_docs`.

A change is not done until `flutter analyze --fatal-infos` is clean and the suite passes. CI runs both as well, plus the runtime owner-walk test and an APK payload check; a local run is still the full suite signal.

## The runtime payload is the trap

`android/app/src/main/jniLibs/` and `android/app/src/main/assets/runtime/` are gitignored (~150 MB). A plain `flutter build apk` installs and launches, but Chat silently falls back to `FakeHarness` ("runtime not installed"). Release builds ship only `assets/runtime.json` and download `runtime-v<tag>.tar.gz` from the app release that first carried that runtime; later releases reuse it, and a pins change makes the next release the owner. A local build that still has `assets/runtime/` installs from the APK and never downloads.

```sh
bash ./tool/fetch_runtime.sh /tmp/rt
bash ./tool/bundle_runtime.sh /tmp/rt
flutter build apk --debug
```

Needs `python3`, `patchelf`, `readelf` (binutils) and `dpkg-deb` or `bsdtar`. `tool/AGENTS.md` covers the scripts and the four device failures they encode; do not remove those details.

## Gotchas

- `minSdk = 37`: only Android 17 devices install. The Galaxy S26 Ultra is the test device.
- Debug builds are `applicationId app.pocketassistant.debug`, label "Pocket Assistant Debug", versionName `-debug`, skip the updater, and install beside the release app with separate data, runtime and key.
- Every push to `main` touching files outside `site/**`, `docs/**` and `*.md` publishes a pre-release `v<base>-pre+<n>`; the stable `v<base>` is dispatched manually and its body lists commits since the last stable (`git log last_stable..HEAD`), not the concatenated pre-release bodies. Version codes come from one clock (`unix_seconds - 1500000000`), so any later build outranks every earlier one. Tags are never reused.
- On device: Settings → About → Runtime → Install. It wipes the partial rootfs first, so retries are safe.
- The version shown in Settings comes from `lib/app_version.dart` (`APP_VERSION` dart-define); bump it with `pubspec.yaml`.
- `android:allowBackup="false"`: the provider key lives in the Keystore and is not backed up. Secure storage reads/writes on a startup path carry a 5 s timeout so startup cannot hang on a wedged keystore.
- Exception: the GitHub bug-report token (`lib/report/github_report.dart`) reads, writes and deletes secure storage with no timeout yet.
- `runtime/pins.json` claims checksums are verified at install time; today they are verified at fetch time only. Do not rely on the app re-checking.
- No codegen, no migrations, no backend. Never commit runtime binaries.
- Chat is read-only: consequential calls are blocked with a reason to file a task through `create_task`; proactive runs may only `create_task`; review and improvement are read-only. Only `task:<id>` origins may park a consequential call for approval; the approval gate is fail-closed (guest blocks if the gate is unreachable, app blocks on error), `resolve_improvement` is in Chat's tool set, and both improvement tools (`resolve_improvement`, `propose_improvement`) are safe. Known exception: a connector (MCP) server listed in `mcp.json` is allowed for every origin, so a connector write tool can still be called from Chat without a card.
- The bash gate is a best-effort pattern match, not a shell parser: risky patterns and bash redirections/`tee` outside `/workspace` ask (`bash-redirect-outside-workspace`), but scripts, variables and encodings can slip past. MCP tools parse `mcp__<server>__<tool>` with legacy `server__tool` fallback.
- Improvement is a fifth profile (`pocket-improvement`), not a screen or settings row: it runs on the 24 h schedule and after any Chat turn whose 12-message digest (improvement notices excluded) matches `remember|forget|actually|correction|wrong`; history keeps the newest 50 proposals; only low-risk memory additions/updates auto-apply with undo (adds get `improvement` provenance, updates keep the entry's original source); memory removals and all skill changes stage for Chat-only approval via `resolve_improvement`; system/bundled skills are never editable.

## How to work here

- Take the smallest change that fully solves the task: reuse what exists, keep the structure a file already has, and delete rather than add.
- Every fix gets its check — a test, or a self-check if it is a script. A runtime-only path that cannot be unit-tested should say what was verified by hand.
- A behavior that leaves the app, such as a new tool or a changed contract, also updates `site/`, the generated `assets/agent_docs.md`, and the local `AGENTS.md` for that area.
- When a new area grows rules of its own, add an `AGENTS.md` next to it and a row in the table above, instead of another paragraph here.
