# Releases and updates

Pocket Assistant updates itself from GitHub Releases. A release carries two
fixed-name assets; the app checks a manifest, downloads the APK, verifies its
size and SHA-256, and hands it to the Android system installer. Nothing installs
without the user tapping through the installer.

```
pubspec.yaml ──► flutter build apk --release ──► app-release.apk
                                                        │
                                          tool/release_assets.sh
                                                        │
                                    version.json + pocket-assistant.apk
                                                        │
                                        GitHub release (existing tag)
                                                        │
   app ── GET latest/download/version.json ──► newer? ──► download APK
                                                        │
                                     size + SHA-256 ──► UpdateChannel ──► installer
```

| File | Owns |
|---|---|
| `pubspec.yaml` | `versionName` and `versionCode` |
| `lib/app_version.dart` | The version string the app displays and matches notes against |
| `lib/update/updater.dart` | Check, download, verify, install |
| `lib/update/release_info.dart` | Parsing and validating `version.json` |
| `lib/update/update_platform.dart` | The Android method channel |
| `lib/update/release_notes.dart` | The once-per-version changelog |
| `lib/widgets/update_banner.dart` | The update bar and the tap that starts it |
| `lib/widgets/changelog_dialog.dart` | The "What's new" dialog |
| `android/app/src/main/kotlin/app/pocketassistant/UpdateChannel.kt` | Version read, APK checks, installer intent |
| `tool/release_assets.sh` | Produces the two assets locally |
| `.github/workflows/release-build.yml` | Signed build on the runner |
| `.github/workflows/release-assets.yml` | URL-based alternative |

## Version numbers

Android reads both values from `pubspec.yaml`:

```yaml
version: 0.9.1+37
```

`0.9.1` is `versionName`; `37` is `versionCode`. `android/app/build.gradle.kts`
passes `flutter.versionName` and `flutter.versionCode` straight through.

`lib/app_version.dart` holds the version the app shows and matches changelog
notes against. It defaults to the value in `pubspec.yaml` and the release
workflows override it:

```dart
const String appVersion = String.fromEnvironment('APP_VERSION', defaultValue: '0.11.1');
```

Both workflows pass `--dart-define=APP_VERSION=<versionName>` so Settings →
About → **Version** and the changelog marker match the APK that was built.

`versionName` is what Android reports and what the update banner shows, taken
from the release manifest rather than the build. Release builds compute
`versionCode` on the runner from one clock shared by both channels, not from
`pubspec.yaml`:

| Build | `versionCode` | Example for 12 Dec 2026 |
|---|---|---|
| Stable and canary | `unix_seconds - 1500000000` | `297096381` |

Every build outranks every earlier build, whichever channel it came from: a
canary pushed after a stable still installs, and a stable released after a canary
still installs. A canary user can therefore switch back as soon as the next
stable is built, not the next day. The value stays inside Android's 32-bit code
until 2084; the only collision is two builds that start in the same second.

The updater only offers a release whose `versionCode` is strictly greater than
the installed one. A missing bump means "up to date" forever, no matter what was
published.

## Release assets

Two files, both attached to the release, both read from
`https://github.com/pocket-assistant/pocket-assistant/releases/latest/download`:

| Asset | Shape |
|---|---|
| `version.json` | `{"versionCode":37,"versionName":"0.9.1","sha256":"<64 hex>","size":<bytes>}` |
| `pocket-assistant.apk` | The signed, arm64 release APK under a fixed name |

The APK URL is built in `lib/update/updater.dart`, not read from the manifest.
A tampered `version.json` can therefore advertise a bad checksum or a wrong
version, but cannot redirect the download to another host. Every field is
treated as untrusted: `ReleaseInfo.parse` requires a positive integer
`versionCode`, a non-empty `versionName` of at most 32 characters, a 64-hex
`sha256`, and a positive `size`. Anything else is a malformed manifest, and the
check fails quietly.

## Stable and canary

Two channels share one package (`app.pocketassistant`) and one release key:

| Channel | Source | How it is published |
|---|---|---|
| Stable | `releases/latest/download/…` | A normal GitHub release with `version.json` and `pocket-assistant.apk` |
| Canary | `releases/download/canary/…` | A rolling prerelease tagged `canary`; its two assets are replaced on every push to `main` |

`ReleaseChannel` in `lib/update/release_channel.dart` owns the three URLs
(manifest, APK and release notes). GitHub's `latest` deliberately ignores
prereleases, so the canary release never becomes the stable one, and the fixed
tag means the canary URLs never move.

Settings → About → **Update channel** switches between them. The choice is
saved in `provider.json` and survives a restart; changing it points the updater
at the other URLs and runs a check immediately. The switch is hidden in debug
builds, which have no updater.

Canary updates arrive on every push, not once a day. Because both channels ship
the same package, installing a canary replaces the stable app (data, key and
runtime are kept), and the next stable built after it installs over it. Only a
build signed with the same release key can do that; the signature check on
install is what stops anything else.

The workflow is `.github/workflows/canary-build.yml`. It runs on every push to
`main` that touches code (docs-only pushes are skipped), names the build
`<version>+<run>`, and creates or updates the `canary` prerelease.

### The update flow

1. **Check.** `Updater` is created once in `lib/app.dart` when the app has no
   injected settings, and `check()` runs at launch. A lifecycle observer runs it
   again on every resume. It fetches `version.json` with a 10-second timeout and
   compares the version code to the installed one from
   `UpdateChannel.kt`.
2. **Offer.** A newer release sets the stage to `available`; the slim banner
   above the tab bar appears, and Settings → About → Updates shows the version.
   Nothing is downloaded yet.
3. **Download.** Tapping **Update** calls `download()`: the APK goes to
   `updates/pocket-assistant-<versionCode>.apk` in the cache directory. Progress
   is reported at 1% steps. An existing file of that name is deleted first.
4. **Verify.** The received byte count must equal `size`, and the SHA-256 of the
   file must equal `sha256`. Either failure deletes the file and returns to
   `available` with a message ("incomplete" or "checksum"). The installer is
   never called with unverified bytes.
5. **Install.** **Install** calls the `pocketassistant/update` channel. Kotlin
   checks the bytes again, checks the package name, checks the version code, and
   requires the downloaded APK's signing certificate to match the installed
   app's. It then opens the system installer through a `FileProvider` URI.
6. **Confirm.** The Android installer is the last tap. There is no silent
   install; the app cannot and does not bypass that confirmation.

If "install unknown apps" is not granted, Kotlin returns `permission` and the UI
says so, with a **Settings** action that opens the per-app unknown-sources page.
A download that fails signature or version checks throws, and the UI reports
that the installer refused the update.

The update check failing is normal: offline at launch leaves the same state and
no error, because a failed check is not a broken install.

## The release build workflow

`.github/workflows/release-build.yml` builds the same signed APK on a GitHub
runner. It is `workflow_dispatch` only, with one input: an existing release tag.

```
Actions → Build release assets → Run workflow → tag: v0.9.1
```

What it does, in order:

1. Checks out `main`, sets up Java 17 and Flutter 3.47.2.
2. `flutter pub get`.
3. Installs the runtime toolchain (`patchelf`, `binutils`).
4. Caches `/tmp/rt` keyed on `runtime/pins.json`, then runs
   `tool/fetch_runtime.sh` and `tool/bundle_runtime.sh`.
5. Restores the signing key from four repository secrets —
   `ANDROID_KEYSTORE_BASE64` (the keystore file, base64-encoded),
   `ANDROID_KEYSTORE_PASSWORD`, `ANDROID_KEY_ALIAS` and
   `ANDROID_KEY_PASSWORD` — into `android/key.properties`. That file is
   gitignored; it is written to the runner's temp directory for the duration of
   the job and never committed.
6. Reads the version name from `pubspec.yaml`, computes the date-based
   version code, and runs `flutter build apk --release --target-platform
   android-arm64` with `--build-number` and `--dart-define=APP_VERSION`.
7. Runs `tool/release_assets.sh` with those same values, producing
   `dist/version.json` and `dist/pocket-assistant.apk`.
8. Verifies the APK with `apksigner`, comparing the signing certificate to the
   expected release certificate. A build signed with the wrong key fails here,
   before it can become an update.
9. Uploads both assets with `gh release upload <tag> … --clobber`.

The workflow does not create the release or the tag: create the GitHub release
first, with notes, then dispatch this workflow with that tag. `--clobber`
replaces assets from an earlier dispatch, which is the normal way to redo a
release.

### The runtime payload is not optional

The runtime (about 150 MB of PRoot, loaders, libraries, rootfs and Pi) is
gitignored. Without steps 4–5 the build succeeds and the app installs, but it
falls back to `FakeHarness` and Chat says the runtime is not installed. The
workflow fetches and bundles before building for the same reason CI does.

## Changelog

The changelog is the GitHub release body, shown once per installed version.

`ReleaseNotesStore` in `lib/update/release_notes.dart`:

- Compares the marker in `changelog.json` against `appVersion`.
- If they differ, fetches
  `GET https://api.github.com/repos/pocket-assistant/pocket-assistant/releases/tags/v<appVersion>`
  with a GitHub API version header and a `PocketAssistant/<version>` user agent.
- Uses the release `name` as the title (falling back to
  `Pocket Assistant <version>`) and the `body` as the content, truncated at
  20,000 characters.
- Writes `{"seen":"0.9.1"}` to `changelog.json` in the app support directory,
  beside `provider.json` but deliberately not in it: a corrupt changelog must
  never take the settings with it.
- Returns null when the tag is missing, the body is empty, or the request fails.
  No marker is written, so the next launch tries again.

`lib/app.dart` calls `takeUnseen()` after loading storage. The dialog is shown
from a post-frame callback so it cannot delay the shell, and
`ChangelogDialog` renders the Markdown with a **Got it** button. The version
must match the tag minus the `v`: a release tagged `v0.9.1` needs
`appVersion = '0.9.1'`, or the notes will never appear.

A failed marker write means the notes appear again next launch. That is the safe
failure: showing release notes twice is better than losing them.

### What the agent reads: the changelog cache

The dialog shows one release's notes once. The agent asks a different question —
"what changed recently" — so `lib/update/release_history.dart` keeps a separate
copy for `read_changelog` under its own names: `release-history.json` in the app
support directory and `workspace/.pocket/changelog.md` in the guest.

`fetchReleaseHistory()` reads
`GET /repos/pocket-assistant/pocket-assistant/releases?per_page=30`, keeps only
tags shaped like `v<x.y.z>` or `v<x.y.z>-pre+<n>` (so `runtime-*` payload
releases and evidence tags are ignored), drops drafts, and sorts newest first by
`published_at`. The list is reused for six hours and a failed refresh falls back
to the stale copy, or to a short stub when there is none.

`buildChangelogMarkdown` then filters by the installed build:

| Installed | Notes included |
|---|---|
| `0.11.3` (stable) | Stable notes only, newest first, down to `v0.11.3` inclusive. |
| `0.11.3-pre+24` | Every stable note (the full release context), then pre-release notes down to `v0.11.3-pre+24`. Later pre-releases are excluded. |

The installed tag is matched exactly. When it is not among the 30 fetched
releases, every fetched note of that category is included and the header says
so. Stable entries stay in a pre-release build even when they were published
after it: they are the full release notes, not a newer build the user has.
Each entry is a `## <version> — <date> — stable|pre-release` section, bodies are
capped at 20 KB and the file at 120 KB, and `read_changelog` lists the
sections, returns the newest N, or returns `all`.

## Building a release locally

The alternative to the workflow, and the only way to sign with a key that is not
in repository secrets:

1. Put the signing material in `android/key.properties` (gitignored). Without
   that file, `android/app/build.gradle.kts` falls back to debug signing.
2. Fetch and bundle the runtime, then build:

   ```sh
   bash ./tool/fetch_runtime.sh /tmp/rt
   bash ./tool/bundle_runtime.sh /tmp/rt
   flutter build apk --release --target-platform android-arm64
   ```

3. Produce the two assets from the built APK and the pubspec version:

   ```sh
   bash tool/release_assets.sh \
     build/app/outputs/flutter-apk/app-release.apk 0.9.1 37
   ```

   That writes `dist/version.json` and `dist/pocket-assistant.apk`.

4. Attach them to an existing release:

   ```sh
   gh release upload v0.9.1 dist/pocket-assistant.apk dist/version.json --clobber
   ```

### The URL flow

`.github/workflows/release-assets.yml` is the older, build-free path. It takes
`apk_url`, `tag`, `version_code` and `version_name`, downloads the signed APK
with `curl`, computes `size` and `sha256` from the file itself, writes
`version.json` inline, and uploads both assets.

It does not build, bundle the runtime, or check the signature. Use it when the
APK was built somewhere else and you can supply a public URL; use
`release-build.yml` when the runner should produce and verify the APK.

## Install caveats

- **Release and debug signatures are not interchangeable.** Android refuses to
  update an app with an APK signed by a different key. A debug build cannot
  update a release build, and a locally built release cannot update one signed by
  the CI key. The install fails; uninstall the other build first. The app's own
  message is only that the installer refused the update, so check the channel
  exception when diagnosing it.
- **Uninstalling deletes the app's data.** Settings, the provider key in the
  Keystore, the connectors key, memory, skills, the transcript, the installed
  runtime and the MCP config all live in app storage and go with the uninstall.
  Reinstalling the runtime is a separate step afterwards.
- **Android 17, arm64 only.** `minSdk = 37` and the release workflow targets
  `android-arm64`; the JNI payload is `arm64-v8a`. Older devices and 32-bit
  devices cannot install the build.
- **Unknown apps permission.** Android asks once per app before the installer
  will open. The update UI links to the right settings page when it is missing.
- **Only the latest release is visible.** The manifest URL is
  `releases/latest/download`, so drafts and pre-releases are invisible and an
  older build cannot be installed through the app. Downgrades are not offered;
  the check is strictly "newer".
- **Both assets must exist.** A release missing `version.json` or
  `pocket-assistant.apk` fails the check with a 404 and no update is offered.
  The changelog does not depend on the assets and may still appear.
- **A rebuild must keep the version.** Re-uploading assets for the same
  `versionCode` with `--clobber` is fine; publishing a new `versionCode` without
  bumping `appVersion` leaves the changelog showing the old notes.

## Troubleshooting

| Symptom | Check |
|---|---|
| "Up to date" after publishing | `versionCode` in `pubspec.yaml` and in `version.json`; it must exceed the installed code |
| "The download did not match the release checksum" | Re-run `tool/release_assets.sh` after the final APK; assets and manifest must come from the same file |
| "The download was incomplete" | The upload is truncated or a proxy is altering the body; compare `size` with the file on the release |
| Installer refuses the APK | Different signing key, package name or version code; check `apksigner` and the release certificate |
| Update banner never appears | Release is a draft or pre-release, or the assets are not on the release the app considers latest |
| Changelog never shows | `appVersion` does not equal the tag minus `v`, the release body is empty, or GitHub was unreachable |
| App updates but Chat says the runtime is missing | The APK was built without `tool/fetch_runtime.sh` and `tool/bundle_runtime.sh` |
