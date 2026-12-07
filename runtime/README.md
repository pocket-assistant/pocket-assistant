# runtime/

Pinned artefacts for the on-device runtime. **No binaries are committed here** —
only `pins.json` and this note. `tool/fetch_runtime.sh` downloads each artefact,
verifies it against the pinned checksum, and assembles the layout the app expects.

## What the script produces (measured, 2026-12-07)

```
221 MB   total
 220 MB  rootfs/                 ubuntu-base 24.04.3, extracted
 118 MB    rootfs/usr/local/bin/pi   Pi 1.8.0, single-file Bun executable
 296 KB  proot                   termux build, Android-linked
  28 KB  libexec/proot/loader    + loader32
  36 KB  lib/libtalloc.so.2      proot's only shared dependency
```

Both tarballs verified against `pins.json` at fetch time (`shasum -a 256 -c`), and
the script fails if `proot`, the loader, `libtalloc.so.2`, `rootfs/bin/sh` or
`usr/local/bin/pi` is missing at the end.

## The layout the app checks for

`RuntimeLayout.isReady` requires all five of: `proot`, `libexec/proot/loader`,
`lib/libtalloc.so.2`, `rootfs/bin/sh`, `rootfs/usr/local/bin/pi`. Missing any one
of them fails at exec time with an error that says nothing useful, which is why
readiness is checked before the app claims to have an agent.

## Three things PRoot needs that are not obvious

1. `PROOT_LOADER` — the termux build bakes in a prefix that does not exist in our
   app; without the variable PRoot cannot start a tracee.
2. `LD_LIBRARY_PATH` — `proot` links against `libtalloc.so.2`, which Android's
   linker will not find on its own.
3. `PROOT_TMP_DIR` — PRoot extracts its loader to a temp dir on some paths; point
   it at app storage, not `/tmp`, which an app cannot write.

`ProotRuntime.environment` sets all three. None of them is optional and none is
discoverable from the error you get if it is missing.

## Why Ubuntu and not Alpine

Pi's `pi-linux-arm64` binary is dynamically linked against
`/lib/ld-linux-aarch64.so.1` — glibc. Alpine is musl, so Pi does not start there
at all. The rootfs is `ubuntu-base` for that reason, and it costs about 30 MB
compressed.

## Why Pi is bundled rather than downloaded at first run

A first-run download makes the app depend on a URL that can move, on the device
that is supposed to work offline. Bundling costs install size and is verifiable:
the same checksum, every build, in `pins.json`.

The cost is real and is the open decision: 221 MB of runtime beside a ~57 MB APK.
