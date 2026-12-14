# tool/ — runtime and release scripts

Order matters: `fetch_runtime.sh` → `bundle_runtime.sh` (which calls `verify_runtime.sh`) → build → `runtime_archive.sh` for a release. `release_assets.sh` writes `version.json` beside the APK.

Do not remove these; each one was a device failure:

- `--hard-dereference` when tarring the rootfs — Android denies `link()` inside app data.
- Absolute-symlink rewrite relative to the rootfs root, plus the escape guard — toybox tar rejects absolute or escaping symlinks.
- `useLegacyPackaging = true` and `keepDebugSymbols` — jniLibs must extract to `nativeLibraryDir` or PRoot cannot execute.
- proot's `DT_NEEDED` retargeted to `libtalloc.so`, plus `libandroid-shmem`; loader32 is intentionally not shipped.

Other rules:

- The runtime sidecar fetch follows redirects (`curl -fLsS`); a release asset URL that redirects is normal.
- `runtime_archive.sh` picks the owner: a stable always owns its payload, a pre-release may reuse an earlier owner's asset. A published tar is never replaced.
- `build_agent_docs.sh` concatenates `site/` into `assets/agent_docs.md`; run it after editing the handbook.
- Scripts are bash with `python3`, `patchelf`, `readelf` and `dpkg-deb`/`bsdtar`. No npm, no build step.
- CI fetches and bundles the runtime, then asserts the APK payload. Keep that order: fetch/bundle → analyze → test → build.
- Checksums are verified at fetch time. `runtime/pins.json`'s wording about install-time verification is aspirational; do not rely on it.
