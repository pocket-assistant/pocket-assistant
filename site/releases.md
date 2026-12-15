# Releases and updates

Pocket Assistant updates itself from GitHub Releases. A release carries two
fixed-name updater assets — a manifest and the APK — and the app checks the
manifest, downloads the APK, verifies its size and SHA-256, and hands it to the
Android system installer. Nothing installs without the user tapping through the
installer. The runtime payload ships on the same release as
`runtime-v<tag>.tar.gz` beside a `runtime.json` sidecar; the APK carries only
the sidecar, never the 150 MB payload.

```
push to main ──► pre-release.yml ──► v<base>-pre+<n>
workflow_dispatch ──► release-build.yml ──► v<base>

signed arm64 APK (DEVTOOLS=true, --dart-define=APP_VERSION=<versionName>)
        │  versionName + clock versionCode
        ▼
tool/release_assets.sh ──► version.json + pocket-assistant.apk
        │
        ├── runtime.json (+ runtime-v<tag>.tar.gz when this release owns the pins)
        ▼
GitHub release (prerelease or stable)

app ── stable ─────────────────► releases/latest/download/version.json
app ── pre-release ──► releases API ──► newest prerelease tag
                                   └──► releases/download/<tag>/version.json
        │
        ▼ newer? ──► download APK ──► size + SHA-256 ──► UpdateChannel ──► installer
```

| File | Owns |
|---|---|
| `pubspec.yaml` | The base `versionName`; the `+N` suffix is a placeholder for local builds, not the release `versionCode` |
| `lib/app_version.dart` | The version string the app displays and matches notes against (default `0.11.4`) |
| `lib/update/release_channel.dart` | The Stable and Pre-release channel definitions and the releases API list |
| `lib/update/updater.dart` | Check, pre-release tag resolution, download, verify, install |
| `lib/update/release_info.dart` | Parsing and validating `version.json` |
| `lib/update/update_platform.dart` | The Android method channel |
| `lib/update/release_notes.dart` | The once-per-version changelog |
| `lib/update/release_history.dart` | The release-history cache and the changelog the agent reads |
| `lib/widgets/update_banner.dart` | `UpdateBanner` on Home and `ComposerUpdatePill` above the Chat and Tasks composers |
| `lib/widgets/changelog_dialog.dart` | The "What's new" dialog |
| `android/app/src/main/kotlin/app/pocketassistant/UpdateChannel.kt` | Version read, APK checks, installer intent |
| `tool/release_assets.sh` | Produces `dist/version.json` and `dist/pocket-assistant.apk` |
| `tool/runtime_archive.sh` | Packs `runtime-v<tag>.tar.gz` and `runtime.json`, and picks the payload owner |
| `.github/workflows/pre-release.yml` | Signed build and prerelease on every push to `main` that touches code |
| `.github/workflows/release-build.yml` | Signed stable build on the runner |
| `.github/workflows/release-assets.yml` | URL-based alternative for an already-built APK |

## Version numbers

`pubspec.yaml` holds the base version and a local placeholder build number:

```yaml
version: 0.11.4+43
```

`android/app/build.gradle.kts` passes `flutter.versionName` and
`flutter.versionCode` straight through, so a plain local build uses
`0.11.4` and `43`. Release workflows ignore the `+43` and pass a clock-based
build number. `pre-release.yml` also passes an explicit `--build-name`
(`<base>-pre+<n>`); `release-build.yml` passes only `--build-number`, so the
stable build name comes from `pubspec.yaml`. Both release channels share the
clock `versionCode` rule.

`lib/app_version.dart` holds the version the app shows and matches changelog
notes against. Its default matches the current base version:

```dart
const String appVersion = String.fromEnvironment('APP_VERSION', defaultValue: '0.11.4');
```

Both release workflows pass `--dart-define=APP_VERSION=<versionName>` so
Settings → **Version** and the changelog marker match the APK that was built.
Stable uses `0.11.4`; a pre-release uses the full `0.11.4-pre+<n>`.

`versionName` is what Android reports and what the update UI shows, taken from
the release manifest rather than the build. Release workflows compute
`versionCode` on the runner from one clock shared by both channels, not from
`pubspec.yaml`:

| Build | `versionCode` | Example for 14 Dec 2026 at 12:00 PM UTC |
|---|---|---|
| Stable and pre-release | `unix_seconds - 1500000000` | `297249600` |

Every build outranks every earlier build, whichever channel it came from: a
pre-release pushed after a stable still installs, and a stable released after a
pre-release still installs. A pre-release user can therefore switch back as soon
as the next stable is built. The value fits Android's 32-bit code; the only
collision is two builds that start in the same second. Do not bump a
`versionCode` by hand for a release: the workflows ignore `pubspec.yaml`'s
`+N`. `release-build.yml` has an optional `code` input as an escape hatch.

The updater only offers a release whose `versionCode` is strictly greater than
the installed one. If a manually supplied `code` is not higher, the release is
"up to date" forever, no matter what was published.

## Release assets

Every app release carries these two files, both read by the updater under fixed
names:

| Asset | Shape |
|---|---|
| `version.json` | `{"versionCode":297249600,"versionName":"0.11.4","sha256":"<64 hex>","size":<bytes>}` |
| `pocket-assistant.apk` | The signed, arm64 release APK under a fixed name |

The APK URL is built by `lib/update/updater.dart`, not read from the manifest.
On Stable it is always
`https://github.com/pocket-assistant/pocket-assistant/releases/latest/download/pocket-assistant.apk`.
On Pre-release it is built from the tag the releases API just resolved:
`https://github.com/pocket-assistant/pocket-assistant/releases/download/<tag>/pocket-assistant.apk`,
with the manifest at the matching `/version.json`. A tampered `version.json`
can therefore advertise a bad checksum or a wrong version, but cannot redirect
the download to another host. Every field is treated as untrusted:
`ReleaseInfo.parse` requires a positive integer `versionCode`, a non-empty
`versionName` of at most 32 characters, a 64-hex `sha256`, and a positive
`size`. Anything else is a malformed manifest, and the check fails quietly.

The runtime payload uses a second pair on the release that owns it:

| Asset | Shape |
|---|---|
| `runtime.json` | `{"url":"<tar URL>","sha256":"<64 hex>","size":<bytes>,"pins":"<12 hex>"}` |
| `runtime-v<tag>.tar.gz` | `rootfs.bin` and `pi` at the top of the archive |

The APK ships `runtime.json` as `assets/runtime.json`, plus the four PRoot
jniLibs and the bundled adb client; it does not contain `assets/runtime/`.
`tool/runtime_archive.sh` identifies the payload by a canonical hash of the
pinned entries in `runtime/pins.json` (a top-level `_` note key is ignored; a
legacy whole-file sidecar still matches and is copied with `pins_canonical`
added while its `pins` stays for installed phones), walks published tags
newest-first, and reuses an owner when the pins match: a stable reuses only a stable owner, and a
pre-release prefers a stable owner, then the newest pre-release owner, and only
publishes its own tar when none exists. A published tar is never replaced; the
sidecar's checksum would no longer match a rebuild. `runtime.json` is uploaded
before the updater APK, and the owner tar before its sidecar, so nothing points
at a missing payload.

## Stable and pre-release

Two channels share one package (`app.pocketassistant`) and one release key:

| Channel | Source | How it is published |
|---|---|---|
| Stable | `releases/latest/download/…` | `release-build.yml`, dispatched manually with `tag=v<base>`; creates the release if it is missing |
| Pre-release (labelled **Pre-release**; enum `ReleaseChannel.canary`) | `releases?per_page=10` resolves the newest prerelease, then `releases/download/<tag>/…` | `pre-release.yml` on every push to `main` that touches code; publishes `v<base>-pre+<n>` |

GitHub's `latest` deliberately ignores prereleases, so a pre-release never
becomes the stable one. The Pre-release channel does not use a fixed tag: on
every check it asks the releases API for the newest prerelease by publish time
among tags starting with `v` (so `runtime-*` payload tags are ignored), then
builds the manifest and APK URLs from that resolved tag. It never caches the
resolved tag, so a release published after launch is seen on the next check.
When there is no prerelease, the check fails quietly and nothing is offered.

Settings → **Update channel** switches between **Stable** and **Pre-release**.
The choice is saved in `provider.json` and survives a restart; changing it
points the updater at the new channel and runs a check immediately. The switch
is hidden in debug builds, which have no updater.

Pre-release updates arrive on every push to `main` that touches code, not once
a day. Because both channels ship the same package, installing a pre-release
replaces the stable app (data, key and runtime are kept), and the next stable
built after it installs over it. Only a build signed with the same release key
can do that; the signature check on install is what stops anything else.

The workflow is `.github/workflows/pre-release.yml`. It also has manual
dispatch and ignores pushes limited to `site/**`, `docs/**` and `*.md`.
It derives `<n>` from the count of existing `v<base>-pre+*` tags and refuses
to reuse a tag. It fetches the runtime and adb payloads, bundles the runtime and
picks its owner, bundles adb, restores the signing key, builds the signed arm64
APK with `DEVTOOLS=true` and `--dart-define=APP_VERSION=<name>`, verifies the
signature, writes notes from the commits since the last stable release, creates
or edits the prerelease, and uploads the payload first and the updater assets
last.

### The update flow

1. **Check.** `Updater` is created once in `lib/app.dart` when the app has no
   injected settings, and `check()` runs at launch. A lifecycle observer runs it
   again on every resume. A pre-release check first resolves the newest
   prerelease tag from the releases API; both channels then fetch
   `version.json` with a 10-second timeout and compare the version code to the
   installed one from `UpdateChannel.kt`.
2. **Offer.** A newer release sets the stage to `available`. On Home,
   `UpdateBanner` appears above the tab bar; on Chat and Tasks,
   `ComposerUpdatePill` appears above the composer. A screen never shows both,
   and Settings → **Updates** shows the version. Nothing is downloaded yet.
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

`.github/workflows/release-build.yml` builds the signed stable APK on a GitHub
runner. It is `workflow_dispatch` only, with two inputs: `tag` (required, the
base version tag) and `code` (optional version-code override; leave it empty).

```sh
gh workflow run release-build.yml -f tag=v0.11.4
# optional escape hatch only:
gh workflow run release-build.yml -f tag=v0.11.4 -f code=297249600
```

The tag must match the base version in `pubspec.yaml` minus `v`, because the
changelog marker and notes lookup use `appVersion` against `v<appVersion>`.

What it does, in order:

1. Checks out `main`, sets up Java 17 and Flutter 3.47.2.
2. `flutter pub get`.
3. Installs the runtime toolchain (`patchelf`, `binutils`).
4. Caches `/tmp/rt` keyed on `runtime/pins.json` and `/tmp/adb-rt` keyed on
   `tool/fetch_adb.sh`, then runs `tool/fetch_runtime.sh` and
   `tool/fetch_adb.sh`.
5. Runs `tool/bundle_runtime.sh`, then `tool/runtime_archive.sh` with
   `RELEASE_TAG` set to the input tag. That picks the payload owner, adds
   `dist/runtime-v<tag>.tar.gz` and `dist/runtime.json` when this release is
   the owner, installs `assets/runtime.json`, and deletes `assets/runtime`
   before the build. The workflow asserts that directory is gone.
6. Bundles the adb client into the APK with `tool/bundle_adb.sh`.
7. Restores the signing key from four repository secrets —
   `ANDROID_KEYSTORE_BASE64` (the keystore file, base64-encoded),
   `ANDROID_KEYSTORE_PASSWORD`, `ANDROID_KEY_ALIAS` and
   `ANDROID_KEY_PASSWORD` — into `android/key.properties`. That file is
   gitignored; the keystore is written to the runner's temp directory for the
   duration of the job and never committed.
8. Reads the base version name from `pubspec.yaml`, computes the clock-based
   version code unless `code` was supplied, and runs
   `flutter build apk --release --no-pub --target-platform android-arm64` with
   `--build-number`, `--dart-define=APP_VERSION` and
   `--dart-define=DEVTOOLS=true`.
9. Runs `tool/release_assets.sh` with those same values, producing
   `dist/version.json` and `dist/pocket-assistant.apk`.
10. Verifies the APK with `apksigner`, comparing the signing certificate to the
    expected release certificate. A build signed with the wrong key fails here,
    before it can become an update.
11. Writes notes from `git log` over the range since the last stable tag
    (excluding the tag being released), not by concatenating pre-release bodies.
    It creates the GitHub release if it is missing, and edits its notes if it
    already exists.
12. Uploads the payload first — `runtime-v<tag>.tar.gz` only when this release
    owns it and it is not already published, then `runtime.json` with
    `--clobber` — and then uploads `dist/pocket-assistant.apk` and
    `dist/version.json` with `--clobber`.

The workflow creates the release (and tag) if missing. `--clobber` replaces
the updater assets and `runtime.json` from an earlier dispatch, which is the
normal way to redo a release; a published `runtime-v<tag>.tar.gz` is left
alone.

### The runtime payload is not optional

The runtime (about 150 MB of PRoot, loaders, libraries, rootfs and Pi) is
gitignored. Release builds run `bundle_runtime.sh` and `runtime_archive.sh`
before building so the release carries the tar and sidecar, and the APK ships
only `assets/runtime.json` for the in-app installer to download and verify. If
a local release build skips those steps it can install without the runtime; Chat
then falls back to `FakeHarness` and says the runtime is not installed. CI
fetches and bundles the payload as well, so the debug APK it checks carries the
full payload.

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
- Writes `{"seen":"0.11.4"}` (or the full pre-release version string) to
  `changelog.json` in the app support directory, beside `provider.json` but
  deliberately not in it: a corrupt changelog must never take the settings with
  it.
- Returns null when the tag is missing, the body is empty, or the request fails.
  No marker is written, so the next launch tries again.

`lib/app.dart` calls `takeUnseen()` after loading storage. The dialog is shown
from a post-frame callback so it cannot delay the shell, and
`ChangelogDialog` renders the Markdown with a **Got it** button. The version
must match the tag minus the `v`: a release tagged `v0.11.4` needs
`appVersion = '0.11.4'`, and a prerelease tagged `v0.11.4-pre+5` needs
`appVersion = '0.11.4-pre+5'`, or the notes will never appear.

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
releases and other tags are ignored), drops drafts, and sorts newest first by
`published_at`. The cache is reused for six hours. It is also refetched when the
cached list does not contain the installed build, because a fresh cache that
predates this build would answer with older notes; the cache's `checkedFor`
field records the build a fetch was made for, so a tag the releases never had is
not refetched on every harness build. When a refresh fails offline, the stale
cache still answers; with no cache at all it falls back to a short stub.

`buildChangelogMarkdown` then filters by the installed build:

| Installed | Notes included |
|---|---|
| `0.11.4` (stable) | Stable notes only, newest first, down to `v0.11.4` inclusive. |
| `0.11.4-pre+24` | Every stable note (the full release context), then pre-release notes down to `v0.11.4-pre+24`. Later pre-releases are excluded. |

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
2. Fetch and bundle the runtime and adb payloads, pick the runtime owner, and
   build with the clock version code:

   ```sh
   bash ./tool/fetch_runtime.sh /tmp/rt
   bash ./tool/fetch_adb.sh /tmp/adb-rt
   bash ./tool/bundle_runtime.sh /tmp/rt
   RELEASE_TAG=v0.11.4 bash ./tool/runtime_archive.sh
   bash ./tool/bundle_adb.sh /tmp/adb-rt
   code=$(( $(date -u +%s) - 1500000000 ))
   flutter build apk --release --target-platform android-arm64 \
     --build-name 0.11.4 --build-number "$code" \
     --dart-define=APP_VERSION=0.11.4 --dart-define=DEVTOOLS=true
   ```

3. Produce the two updater assets from the built APK and the same version and
   code:

   ```sh
   bash tool/release_assets.sh \
     build/app/outputs/flutter-apk/app-release.apk 0.11.4 "$code"
   ```

   That writes `dist/version.json` and `dist/pocket-assistant.apk`.

4. Attach them to the release, payload first. Upload the runtime tar and
   sidecar only if `runtime_archive.sh` wrote a tar for this release (the owner
   case); otherwise the APK's `assets/runtime.json` already reuses an older
   owner:

   ```sh
   asset=dist/runtime-v0.11.4.tar.gz
   if [ -f "$asset" ]; then
     gh release upload v0.11.4 "$asset"
     gh release upload v0.11.4 dist/runtime.json --clobber
   fi
   gh release upload v0.11.4 dist/pocket-assistant.apk dist/version.json --clobber
   ```

### The URL flow

`.github/workflows/release-assets.yml` is the older, build-free path. It takes
`apk_url`, `tag`, `version_code` and `version_name`, downloads the signed APK
with `curl`, computes `size` and `sha256` from the file itself, writes
`version.json` inline, and uploads both assets with `--clobber`.

It does not create the release, build, bundle the runtime, or check the
signature. Use it when the APK was built somewhere else and you can supply a
public URL; use `release-build.yml` when the runner should produce and verify
the APK.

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
- **Only one channel's releases are visible.** Stable reads only GitHub's
  `latest` release, so drafts and prereleases are invisible there; Pre-release
  reads only the newest prerelease. Downgrades are not offered; the check is
  strictly "newer".
- **Both updater assets must exist.** A release missing `version.json` or
  `pocket-assistant.apk` fails the check with a 404 and no update is offered.
  The changelog does not depend on the assets and may still appear. A release
  missing the runtime assets leaves the runtime installer unable to download the
  payload.
- **A rebuild must keep the base version for the changelog.** Re-uploading
  assets for the same `versionCode` with `--clobber` is fine; a new
  `versionCode` with the same base `appVersion` keeps the same changelog
  marker, so note changes need a new base version.

## Troubleshooting

| Symptom | Check |
|---|---|
| "Up to date" after publishing | `version.json`'s `versionCode` must exceed the installed code; check the workflow run and any `code` override, and for Stable that the release is not a draft or prerelease |
| "The download did not match the release checksum" | Re-run `tool/release_assets.sh` after the final APK; assets and manifest must come from the same file |
| "The download was incomplete" | The upload is truncated or a proxy is altering the body; compare `size` with the file on the release |
| Installer refuses the APK | Different signing key, package name or version code; check `apksigner` and the release certificate |
| Update banner or pill never appears | Release is a draft or on the other channel, or the two updater assets are not on the release the channel resolves |
| Changelog never shows | `appVersion` does not equal the tag minus `v`, the release is not published, the release body is empty, or GitHub was unreachable |
| Changelog looks stale after a new build | The cached list is refreshed when the installed build is missing; check the fetch failed or the tag is not in the newest 30 releases |
| App updates but Chat says the runtime is missing | The APK has no `assets/runtime.json`, or the release it names is missing `runtime-v<tag>.tar.gz` or `runtime.json` |
