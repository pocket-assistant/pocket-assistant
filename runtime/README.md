# runtime/

Pinned artefacts for the on-device runtime. **No binaries are committed here** —
only `pins.json` and this note. `tool/fetch_runtime.sh` downloads each artefact,
verifies it against the checksum below, and assembles the layout the app expects.

## The layout the app expects

```
<support dir>/
  proot                    Android-linked, executable (from the termux build)
  rootfs/                  extracted glibc userland
    usr/local/bin/pi       Pi, single-file Bun executable
```

`ProotRuntime.isReady` is true only when `proot` and `rootfs/bin/sh` are both
present, and it says the path when they are not.

## Why Ubuntu and not Alpine

Pi's published `pi-linux-arm64` binary is dynamically linked against
`/lib/ld-linux-aarch64.so.1` — glibc. Alpine is musl, so Pi does not start there
at all; that is a fact about the artefact, not a preference. The rootfs is
`ubuntu-base` for that reason alone, and it costs about 30 MB compressed.

## Why Pi is bundled rather than downloaded at first run

A first-run download makes the app dependent on a network and a URL that can
move, on the device that is supposed to work offline. Bundling costs release
size and is verifiable: the same checksum, every build, in `pins.json`.
