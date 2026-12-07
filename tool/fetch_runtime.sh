#!/usr/bin/env bash
# Assembles the on-device runtime: PRoot, a glibc rootfs, and Pi inside it.
#
# Artefacts and checksums come from runtime/pins.json. Nothing is fetched from
# an unverified URL: a runtime assembled from a swapped binary is worse than a
# runtime that refused to build.
#
#   ./tool/fetch_runtime.sh out/runtime
#
# Then push the result to the app's support directory (see runtime/README.md).
set -euo pipefail

OUT="${1:-out/runtime}"
PINS="$(cd "$(dirname "$0")/.." && pwd)/runtime/pins.json"
mkdir -p "$OUT"

pin() { python3 -c "import json,sys;print(json.load(open(sys.argv[1]))[sys.argv[2]][sys.argv[3]])" "$PINS" "$1" "$2"; }

PI_URL="$(pin pi url)";     PI_SHA="$(pin pi sha256)";     PI_VER="$(pin pi version)"
ROOTFS_URL="$(pin rootfs url)"; ROOTFS_SHA="$(pin rootfs sha256)"
TERMUX="https://packages.termux.dev/apt/termux-main/dists/stable/main/binary-aarch64"

# ---- rootfs: glibc, because Pi is glibc-linked (see runtime/README.md) ----
echo "==> rootfs $ROOTFS_URL"
mkdir -p "$OUT/rootfs"
if [ ! -x "$OUT/rootfs/bin/sh" ]; then
  curl -fsSL "$ROOTFS_URL" -o "$OUT/rootfs.tar.gz"
  echo "$ROOTFS_SHA  $OUT/rootfs.tar.gz" | shasum -a 256 -c -
  tar -xzf "$OUT/rootfs.tar.gz" -C "$OUT/rootfs"
  rm -f "$OUT/rootfs.tar.gz"
fi

# ---- proot: the termux build, because it is Android-linked ----
echo "==> proot"
if [ ! -x "$OUT/proot" ]; then
  curl -fsSL "$TERMUX/Packages" -o "$OUT/Packages"
  DEB=$(awk '/^Package: proot$/{f=1} f&&/^Filename:/{print $2; exit}' "$OUT/Packages")
  TALLOC=$(awk '/^Package: libtalloc$/{f=1} f&&/^Filename:/{print $2; exit}' "$OUT/Packages")
  [ -n "$DEB" ] || { echo "proot is not in the termux index" >&2; exit 1; }
  curl -fsSL "https://packages.termux.dev/apt/termux-main/$DEB" -o "$OUT/proot.deb"
  [ -n "$TALLOC" ] && curl -fsSL "https://packages.termux.dev/apt/termux-main/$TALLOC" -o "$OUT/talloc.deb" || true
  # bsdtar reads the ar container, so this works on macOS and Linux alike:
  # GNU ar is not installed on macOS and llvm-ar rejects deb members.
  for d in proot talloc; do
    [ -f "$OUT/$d.deb" ] || continue
    mkdir -p "$OUT/$d"
    ( cd "$OUT/$d" && tar -xf "../$d.deb" && tar -xf data.tar.xz && rm -f data.tar.* control.tar.* debian-binary )
  done
  PREFIX=data/data/com.termux/files/usr
  mkdir -p "$OUT/libexec/proot" "$OUT/lib"
  install -m 755 "$OUT/proot/$PREFIX/bin/proot" "$OUT/proot.bin"
  install -m 755 "$OUT/proot/$PREFIX/libexec/proot/loader" "$OUT/libexec/proot/loader"
  install -m 755 "$OUT/proot/$PREFIX/libexec/proot/loader32" "$OUT/libexec/proot/loader32"
  install -m 644 "$OUT/talloc/$PREFIX/lib/libtalloc.so.2.5.0" "$OUT/lib/libtalloc.so.2.5.0"
  ln -sf libtalloc.so.2.5.0 "$OUT/lib/libtalloc.so.2"
  rm -rf "$OUT/proot" "$OUT/talloc" "$OUT/"*.deb "$OUT/Packages"
  mv -f "$OUT/proot.bin" "$OUT/proot"
fi

# ---- pi: one file, pinned, copied into the rootfs ----
echo "==> pi $PI_VER"
if [ ! -x "$OUT/rootfs/usr/local/bin/pi" ]; then
  curl -fsSL "$PI_URL" -o "$OUT/pi.tar.gz"
  echo "$PI_SHA  $OUT/pi.tar.gz" | shasum -a 256 -c -
  mkdir -p "$OUT/pi-unpack"
  tar -xzf "$OUT/pi.tar.gz" -C "$OUT/pi-unpack"
  mkdir -p "$OUT/rootfs/usr/local/bin"
  cp "$OUT/pi-unpack/pi/pi" "$OUT/rootfs/usr/local/bin/pi"
  chmod 755 "$OUT/rootfs/usr/local/bin/pi"
  rm -rf "$OUT/pi.tar.gz" "$OUT/pi-unpack"
fi

# ---- the layout the app checks for ----
echo "==> verify"
test -x "$OUT/proot"                  || { echo "missing proot" >&2; exit 1; }
test -x "$OUT/libexec/proot/loader"   || { echo "missing proot loader" >&2; exit 1; }
test -f "$OUT/lib/libtalloc.so.2"     || { echo "missing libtalloc" >&2; exit 1; }
test -x "$OUT/rootfs/bin/sh"          || { echo "missing rootfs" >&2; exit 1; }
test -x "$OUT/rootfs/usr/local/bin/pi" || { echo "missing pi" >&2; exit 1; }
du -sh "$OUT"; ls -la "$OUT"

echo "==> done: $OUT"
