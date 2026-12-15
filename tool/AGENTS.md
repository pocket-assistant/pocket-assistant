# tool/ — runtime and release scripts

Order matters: `fetch_runtime.sh` → `bundle_runtime.sh` (which calls `verify_runtime.sh`) → build → `runtime_archive.sh` for a release. The adb payload runs beside it in the release workflows: `fetch_adb.sh` → `bundle_adb.sh` (which calls `verify_adb.sh`), and those builds pass `DEVTOOLS=true`. The remote-adb helpers (`remote_adb_la.sh`, `phone_mcp.py`, `remote_adb_mac.md`) are separate from the runtime payload. `release_assets.sh` writes `version.json` beside the APK.

Do not remove these; each one was a device failure:

- Hard links are materialised as copies before tarring (`bundle_runtime.sh`) — Android denies `link()` inside app data, and `--hard-dereference` is GNU-only, which macOS `bsdtar` rejects.
- Absolute-symlink rewrite relative to the rootfs root, plus the escape guard — toybox tar rejects absolute or escaping symlinks.
- `useLegacyPackaging = true` and `keepDebugSymbols` — jniLibs must extract to `nativeLibraryDir` or PRoot cannot execute.
- proot's `DT_NEEDED` retargeted to `libtalloc.so`, plus `libandroid-shmem`; loader32 is intentionally not shipped.

Other rules:

- The runtime sidecar fetch follows redirects (`curl -fLsS`); a release asset URL that redirects is normal.
- `runtime_archive.sh` picks the owner for a payload identified by a canonical hash of the pinned entries in `runtime/pins.json` (top-level `_` note keys ignored; legacy whole-file sidecars still match, and copying one adds `pins_canonical` while keeping `pins`): a stable reuses the newest stable owner when the pins match and publishes its own copy only when none exists; a pre-release reuses a stable owner, else the newest pre-release owner, else publishes its own copy. A published tar is never replaced.
- `build_agent_docs.sh` concatenates `site/` into `assets/agent_docs.md`; run it after editing the handbook.
- Scripts are bash with `python3`, `patchelf`, `readelf` and `dpkg-deb`/`bsdtar`. No npm, no build step.
- CI fetches and bundles the runtime, runs analyze, the test suite and the owner-walk test (`runtime_archive_test.sh`), then builds and asserts the APK payload. Keep that order: fetch/bundle → analyze → test → owner walk → build → payload check.
- Checksums are verified at fetch time. `runtime/pins.json`'s wording about install-time verification is aspirational; do not rely on it.
