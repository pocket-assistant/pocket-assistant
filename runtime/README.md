# runtime/

Pinned artefacts for the on-device runtime. **No binaries are committed** — only
`pins.json` and this note. Two scripts, in order:

```sh
./tool/fetch_runtime.sh /tmp/rt      # download + verify into a scratch dir
./tool/bundle_runtime.sh /tmp/rt     # move into the app, where Android decides the split
```

## Where the pieces end up, and why

Android only allows an app to execute from `nativeLibraryDir`, and only for files
shipped as `jniLibs/*.so`. Everything else is copied out of assets on first run.

| Piece | Destination | Why there |
|---|---|---|
| proot | `jniLibs/arm64-v8a/libproot.so` | a program named like a library, because that is the only executable location |
| PRoot loaders | `jniLibs/…/libproot-loader.so`, `libproot-loader32.so` | PRoot execs them; same rule |
| libtalloc | `jniLibs/…/libtalloc.so` | `LD_LIBRARY_PATH` points at the native library dir |
| rootfs | `assets/runtime/rootfs.tar.gz` (29 MB) | copied out and extracted with the platform `tar` on first run |
| Pi | `assets/runtime/pi` (118 MB) | copied into the rootfs, then chmod-ed; PRoot's loader execs it, not `execve` |

Both `jniLibs/` and `assets/runtime/` are gitignored: 150 MB of third-party
binaries do not belong in history, and the checksums in `pins.json` are what make
a rebuild reproducible.

## Measured (2026-12-07)

```
221 MB   fetched runtime
 220 MB    rootfs/                 ubuntu-base 24.04.3 + Pi's 118 MB
 356 KB    jniLibs/                proot, both loaders, libtalloc
 146 MB    assets/runtime/         rootfs.tar.gz 29 MB + pi 118 MB
```

## Three things PRoot needs that are not obvious

1. `PROOT_LOADER` — the termux build bakes in a prefix that does not exist in our
   app; without it PRoot cannot start a tracee.
2. `LD_LIBRARY_PATH` — `proot` links against `libtalloc.so.2`, which Android's
   linker will not find on its own.
3. `PROOT_TMP_DIR` — point it at app storage; `/tmp` is not writable by an app.

`ProotRuntime.environment` sets all three.

## Why Ubuntu and not Alpine

Pi's `pi-linux-arm64` is linked against `/lib/ld-linux-aarch64.so.1` — glibc.
Alpine is musl, so Pi does not start there at all.

## Open decision

Bundling costs ~146 MB of assets beside a ~57 MB APK. Option A for now; the
downsize paths are an OBB/expansion file, or downloading the rootfs on first run.
