# runtime/

Pinned artefacts for the on-device runtime. **No binaries are committed** — only
`pins.json` and this note. Two scripts, in order:

```sh
bash ./tool/fetch_runtime.sh /tmp/rt      # download + verify + patch into a scratch dir
bash ./tool/bundle_runtime.sh /tmp/rt     # move into the app, where Android decides the split
bash ./tool/verify_runtime.sh             # re-check what the APK will ship
```

`fetch_runtime.sh` needs `curl`, `python3`, `tar`, and `dpkg-deb` (or `bsdtar`),
`readelf` and `patchelf`. On Debian:

```sh
apt-get install -y dpkg binutils patchelf python3
```

## Where the pieces end up, and why

Android only allows an app to execute from `nativeLibraryDir`, and only for files
shipped as `jniLibs/*.so`. Everything else is copied out of assets on first run.

| Piece | Destination | Why there |
|---|---|---|
| proot | `jniLibs/arm64-v8a/libproot.so` | a program named like a library, because that is the only executable location |
| PRoot loader | `jniLibs/…/libproot-loader.so` | PRoot execs it; same rule |
| libtalloc | `jniLibs/…/libtalloc.so` | named by `libproot.so`; it ships flat beside it |
| libandroid-shmem | `jniLibs/…/libandroid-shmem.so` | second `DT_NEEDED` of proot; shm emulation on Android |
| rootfs | app release: `runtime-v<tag>.tar.gz` (29 MB) | downloaded on first install and extracted with the platform `tar` |
| Pi | app release: `runtime-v<tag>.tar.gz` (118 MB) | extracted beside the rootfs, then chmod-ed; PRoot's loader execs it, not `execve` |

`jniLibs/` and `assets/runtime/` are gitignored: 150 MB of third-party binaries do
not belong in history, and the checksums in `pins.json` are what make a rebuild
reproducible. CI runs both scripts before the build. `tool/runtime_archive.sh`
then packs `assets/runtime` into `dist/runtime-v<tag>.tar.gz`, writes the
`runtime.json` sidecar (`url`, `sha256`, `size`, `pins`) that the APK ships as
`assets/runtime.json`, and deletes the bundled directory. A local build that
still has `assets/runtime` uses it and never downloads.

A payload is identified by the first 12 characters of `sha256(pins.json)`, not
by the tar's own hash: gzip output is not byte-reproducible, so the tar changes
on every run. The first release that ships a pins hash publishes the tar and is
its owner; every later release with the same pins copies that release's sidecar
into `assets/runtime.json` and uploads nothing. A stable only reuses a stable
owner; a pre-release prefers one and otherwise falls back to the newest
pre-release that still has the payload, so a stable that owns a payload is the
durable copy. A published tar is never replaced, and the old `runtime-<hash>`
payload releases are kept; the app only reads the `url` in its manifest.
`tool/runtime_archive_test.sh` dry-runs those decisions against a fake release
host.

The installer records the manifest it used in `<data>/runtime-installed.json`.
When a later APK ships a manifest with different pins, the Settings row says
**update available** and Install downloads and extracts the new payload once.

`loader32` is deliberately **not** shipped. It is a 32-bit ARM ELF and belongs in
`armeabi-v7a`; our rootfs and Pi are arm64 and PRoot only uses it for 32-bit
tracees. Shipping it in `arm64-v8a` only made an ABI mismatch look valid.

## Measured (2026-12-08)

```
224 MB   fetched runtime
 220 MB    rootfs/                 ubuntu-base 24.04.3 + Pi's 118 MB
  400 KB   jniLibs/                proot, loader, libtalloc, libandroid-shmem
 146 MB   assets/runtime/          rootfs.bin 29 MB + pi 118 MB
```

## Packaging: the jniLibs must be extracted

AGP 9's default (modern) packaging leaves `jniLibs` compressed inside the APK and
sets `android:extractNativeLibs="false"`, so `nativeLibraryDir` is empty and
there is no PRoot to exec. `android/app/build.gradle.kts` sets:

```kotlin
packaging { jniLibs { useLegacyPackaging = true } }
```

which restores install-time extraction. The build succeeding proves nothing
here; check that the APK contains `lib/arm64-v8a/libproot.so` **and** that the
merged manifest says `extractNativeLibs=true`.

## Four things PRoot needs that are not obvious

1. `PROOT_LOADER` — the termux build bakes in a prefix that does not exist in our
   app; without it PRoot cannot start a tracee.
2. `LD_LIBRARY_PATH` — `proot` links against `libtalloc.so` and
   `libandroid-shmem.so`, which Android's linker will not search for on its own.
   The fetch step also rewrites proot's `RUNPATH` to `$ORIGIN` as a belt-and-braces
   measure.
3. `PROOT_TMP_DIR` — point it at app storage; `/tmp` is not writable by an app.
4. `libtalloc.so.2` vs `libtalloc.so` — the termux binary's `DT_NEEDED` says
   `libtalloc.so.2`, but jniLibs only packages names ending in `.so`. Renaming the
   file alone leaves an unresolvable dependency, so `fetch_runtime.sh` runs
   `patchelf --replace-needed libtalloc.so.2 libtalloc.so` and then proves it with
   `readelf -d`. `tool/verify_runtime.sh` re-checks the bundled result.

## DNS

The pinned ubuntu-base tarball ships a **0-byte** `/etc/resolv.conf`, and PRoot
does not proxy DNS: the guest libc reads that file verbatim. With it empty every
provider lookup fails inside Pi with "Temporary failure in name resolution".

`RuntimeDns` writes `<rootfs>/etc/resolv.conf`:

- at install time, forced;
- before every `Process.start`, if the file has no usable `nameserver` line.

It asks `RuntimeChannel.dnsServers()` (Kotlin: `ConnectivityManager` →
`LinkProperties.dnsServers`) for the phone's current resolvers and falls back to
`1.1.1.1` / `8.8.8.8` when the platform cannot answer. That needs
`ACCESS_NETWORK_STATE`. A dangling symlink (as systemd-resolved images ship) is
replaced with a real file.

## Smoke test

After installing, `RuntimeInstaller` runs `proot … /usr/local/bin/pi --version`
once (`ProotRuntime.smokeTest`) and throws with the command's own stderr if it
fails. File-existence checks cannot catch a bad SONAME, a wrong loader path, or
an ELF the linker refuses to map; this can, and it runs before a user sees a
broken chat.

## 16 KB pages

Android 17 devices use 16 KB pages and refuse to map `PT_LOAD` segments aligned
below `0x4000`. `tool/verify_runtime.sh` checks this for every bundled ELF; the
current termux/Ubuntu payloads are all `0x4000`-aligned. The same script reports
each `DT_NEEDED` as system, bundled, or missing.

## Why Ubuntu and not Alpine

Pi's `pi-linux-arm64` is linked against `/lib/ld-linux-aarch64.so.1` — glibc.
Alpine is musl, so Pi does not start there at all.

## Open decision

Bundling costs ~146 MB of assets beside a ~57 MB APK. Option A for now; the
downsize paths are an OBB/expansion file, or downloading the rootfs on first run.