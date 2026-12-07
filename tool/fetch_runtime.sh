#!/usr/bin/env bash
# Assembles the on-device runtime: PRoot plus an Alpine rootfs.
#
# Not part of the Flutter build and not part of CI: it produces a few MB of
# third-party binaries that belong in a versioned release, not in git.
#
#   ./tool/fetch_runtime.sh out/runtime
#
# Then push the result to the app's support directory, or make it an asset once
# the shipping decision is made.
set -euo pipefail

OUT="${1:-out/runtime}"
mkdir -p "$OUT"

ALPINE_VERSION=3.21.3
ALPINE_URL="https://dl-cdn.alpinelinux.org/alpine/v3.21/releases/aarch64/alpine-minirootfs-$ALPINE_VERSION-aarch64.tar.gz"
TERMUX="https://packages.termux.dev/apt/termux-main/dists/stable/main/binary-aarch64"

echo "==> alpine minirootfs $ALPINE_VERSION"
if [ ! -d "$OUT/rootfs" ]; then
  curl -fsSL "$ALPINE_URL" -o "$OUT/rootfs.tar.gz"
  mkdir -p "$OUT/rootfs"
  tar -xzf "$OUT/rootfs.tar.gz" -C "$OUT/rootfs"
  rm -f "$OUT/rootfs.tar.gz"
fi

echo "==> proot (termux build: Android-linked, which is what an app can exec)"
if [ ! -x "$OUT/proot" ]; then
  curl -fsSL "$TERMUX/Packages" -o "$OUT/Packages"
  # resolve the real filenames instead of guessing a revision
  DEB=$(awk '/^Package: proot$/{f=1} f&&/^Filename:/{print $2; exit}' "$OUT/Packages")
  TALLOC=$(awk '/^Package: libtalloc$/{f=1} f&&/^Filename:/{print $2; exit}' "$OUT/Packages")
  [ -n "$DEB" ] || { echo "proot not in the termux index" >&2; exit 1; }
  curl -fsSL "https://packages.termux.dev/apt/termux-main/$DEB" -o "$OUT/proot.deb"
  [ -n "$TALLOC" ] && curl -fsSL "https://packages.termux.dev/apt/termux-main/$TALLOC" -o "$OUT/talloc.deb" || true
  for d in proot talloc; do
    [ -f "$OUT/$d.deb" ] || continue
    mkdir -p "$OUT/$d"
    ( cd "$OUT/$d" && ar x "../$d.deb" && tar -xf data.tar.* )
  done
  cp "$OUT/proot/data/data/com.termux/files/usr/bin/proot" "$OUT/proot"
  chmod +x "$OUT/proot"
  rm -rf "$OUT/proot" "$OUT/talloc" "$OUT/"*.deb "$OUT/Packages"
fi

echo "==> pi inside the rootfs"
cat <<NOTE
  Pi is not fetched here. It starts as a Bun/Node program inside the rootfs and
  needs a decision about packaging (bundle the binary versus download at first
  run). Until that is settled ProotRuntime.isReady() stays false and Chat keeps
  using the fake harness, which at least says it is fake.
NOTE

echo "==> done: $OUT"
ls -la "$OUT"
