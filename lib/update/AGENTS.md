# lib/update — releases, notes, the badge

- Assets are a contract: every app release carries `version.json` and `pocket-assistant.apk` under fixed names (`tool/release_assets.sh`). The updater verifies the APK's SHA-256 before handing it to the installer.
- Channels: stable reads the latest release; the pre-release channel resolves the newest prerelease by publish time and re-resolves the tag on every check, never trusting a cached one. Version codes come from one clock, so a later build always outranks an earlier one.
- `release_notes.dart` shows a build's notes once per installed version, after launch.
- `release_history.dart` builds the changelog the agent reads. A cached list that does not contain the installed build is refetched; `checkedFor` stops a build that is genuinely absent from refetching on every harness build, and an offline fetch keeps the stale cache (issue #22).
- A debug build has a different application id and signature, so it never offers a release APK; Settings hides the channel switch when no updater exists.
- `.github/workflows/release-build.yml` builds the same signed APK on the runner from the `ANDROID_KEYSTORE_BASE64`, `ANDROID_KEYSTORE_PASSWORD`, `ANDROID_KEY_ALIAS` and `ANDROID_KEY_PASSWORD` secrets, then attaches both assets. `release-assets.yml` is the older URL-based alternative.
- `ComposerUpdatePill` sits above the Chat and Tasks composers; `UpdateBanner` covers Home only. One screen never shows both.

Tests: `test/updater_test.dart`, `test/release_channel_test.dart`, `test/release_notes_test.dart`, `test/release_history_test.dart`, `test/update_pill_test.dart`.
