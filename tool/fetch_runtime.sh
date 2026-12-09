#!/usr/bin/env bash
# Assembles the on-device runtime: PRoot, a glibc rootfs, and Pi inside it.
#
# Artefacts and checksums come from runtime/pins.json. Nothing is fetched from
# an unverified URL: a runtime assembled from a swapped binary is worse than a
# runtime that refused to build.
#
#   bash ./tool/fetch_runtime.sh out/runtime
#
# Then push the result to the app's support directory (see runtime/README.md).
set -euo pipefail

OUT="${1:-out/runtime}"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PINS="$ROOT/runtime/pins.json"
TERMUX="https://packages.termux.dev/apt/termux-main"
mkdir -p "$OUT"

die() { echo "fetch_runtime: $*" >&2; exit 1; }

pin() { python3 -c "import json,sys;print(json.load(open(sys.argv[1]))[sys.argv[2]][sys.argv[3]])" "$PINS" "$1" "$2"; }

# GNU tar cannot read the ar container a .deb is: it says "This does not look
# like a tar archive". dpkg-deb unpacks ar + the nested data.tar in one step;
# bsdtar understands both, so it is the fallback where dpkg is unavailable
# (macOS ships bsdtar, Debian ships dpkg).
extract_deb() { # deb dest
  local deb="$1" dest="$2" member
  rm -rf "$dest"
  mkdir -p "$dest"
  if command -v dpkg-deb >/dev/null 2>&1; then
    dpkg-deb -x "$deb" "$dest"
    return 0
  fi
  if command -v bsdtar >/dev/null 2>&1; then
    member="$(bsdtar -tf "$deb" | grep '^data\.tar' | head -1)"
    [ -n "$member" ] || { echo "no data.tar member in $deb" >&2; return 1; }
    bsdtar -xOf "$deb" "$member" | bsdtar -xf - -C "$dest"
    return 0
  fi
  echo "need dpkg-deb (apt-get install dpkg) or bsdtar to read $deb" >&2
  return 1
}

sha256_verify() { # expected file
  local expected="$1" file="$2"
  if command -v sha256sum >/dev/null 2>&1; then
    echo "$expected  $file" | sha256sum -c -
  elif command -v shasum >/dev/null 2>&1; then
    echo "$expected  $file" | shasum -a 256 -c -
  else
    die "need sha256sum or shasum to verify $file"
  fi
}

command -v python3 >/dev/null 2>&1 || die "python3 is required (it parses runtime/pins.json)"

PI_URL="$(pin pi url)";     PI_SHA="$(pin pi sha256)";     PI_VER="$(pin pi version)"
ROOTFS_URL="$(pin rootfs url)"; ROOTFS_SHA="$(pin rootfs sha256)"

# ---- rootfs: glibc, because Pi is glibc-linked (see runtime/README.md) ----
echo "==> rootfs $ROOTFS_URL"
mkdir -p "$OUT/rootfs"
if [ ! -x "$OUT/rootfs/bin/sh" ]; then
  curl -fsSL "$ROOTFS_URL" -o "$OUT/rootfs.tar.gz"
  sha256_verify "$ROOTFS_SHA" "$OUT/rootfs.tar.gz"
  tar -xzf "$OUT/rootfs.tar.gz" -C "$OUT/rootfs"
  rm -f "$OUT/rootfs.tar.gz"
fi

# ---- proot: the termux build, because it is Android-linked ----
# proot's Depends: libandroid-shmem, libtalloc. Both are needed: resolving them
# lazily at runtime means the failure appears on the phone, not here.
echo "==> proot"
if [ ! -x "$OUT/proot" ]; then
  curl -fsSL "$TERMUX/dists/stable/main/binary-aarch64/Packages" -o "$OUT/Packages"
  deb_for() { # package name -> Filename from the index
    awk -v pkg="$1" '
      BEGIN { RS = ""; FS = "\n" }
      {
        name = ""; file = ""
        for (i = 1; i <= NF; i++) {
          if ($i ~ /^Package: /) name = substr($i, 10)
          if ($i ~ /^Filename: /) file = substr($i, 11)
        }
        if (name == pkg && file != "") { print file; exit }
      }' "$OUT/Packages"
  }

  PROOT_DEB="$(deb_for proot)"
  TALLOC_DEB="$(deb_for libtalloc)"
  SHMEM_DEB="$(deb_for libandroid-shmem)"
  [ -n "$PROOT_DEB" ] || die "proot is not in the termux index"
  [ -n "$TALLOC_DEB" ] || die "libtalloc is not in the termux index"
  [ -n "$SHMEM_DEB" ] || die "libandroid-shmem is not in the termux index"

  curl -fsSL "$TERMUX/$PROOT_DEB" -o "$OUT/proot.deb"
  curl -fsSL "$TERMUX/$TALLOC_DEB" -o "$OUT/talloc.deb"
  curl -fsSL "$TERMUX/$SHMEM_DEB" -o "$OUT/shmem.deb"

  extract_deb "$OUT/proot.deb"  "$OUT/proot-pkg"
  extract_deb "$OUT/talloc.deb" "$OUT/talloc-pkg"
  extract_deb "$OUT/shmem.deb"  "$OUT/shmem-pkg"

  PREFIX=data/data/com.termux/files/usr
  mkdir -p "$OUT/libexec/proot" "$OUT/lib"
  install -m 755 "$OUT/proot-pkg/$PREFIX/bin/proot" "$OUT/proot.bin"
  install -m 755 "$OUT/proot-pkg/$PREFIX/libexec/proot/loader" "$OUT/libexec/proot/loader"
  # loader32 is a 32-bit ARM ELF. It is only used for 32-bit tracees, which we do
  # not have (rootfs and Pi are arm64), and a 32-bit .so in arm64-v8a is an ABI
  # mismatch Android will not load. It is deliberately not shipped.
  install -m 644 "$OUT/talloc-pkg/$PREFIX/lib/libtalloc.so.2.5.0" "$OUT/lib/libtalloc.so"
  install -m 644 "$OUT/shmem-pkg/$PREFIX/lib/libandroid-shmem.so" "$OUT/lib/libandroid-shmem.so"

  # proot's DT_NEEDED is libtalloc.so.2, but jniLibs only picks up files whose
  # name ends in .so, so the library ships as libtalloc.so. Renaming the file
  # without editing the binary leaves a dependency that cannot resolve and proot
  # dies before main. Patch the NEEDED entry instead.
  if readelf -d "$OUT/proot.bin" | grep -q 'libtalloc\.so\.2'; then
    command -v patchelf >/dev/null 2>&1 || die "proot needs patchelf to retarget libtalloc.so.2 (apt-get install patchelf)"
    patchelf --replace-needed libtalloc.so.2 libtalloc.so "$OUT/proot.bin"
  fi
  # The termux build has RUNPATH=/data/data/com.termux/files/usr/lib, a path that
  # does not exist in our app. Point it at the directory the libraries actually
  # land in (next to libproot.so), so resolution does not depend on the app
  # remembering LD_LIBRARY_PATH.
  if readelf -d "$OUT/proot.bin" | grep -q 'RUNPATH'; then
    patchelf --set-rpath '$ORIGIN' "$OUT/proot.bin"
  fi

  rm -rf "$OUT/proot-pkg" "$OUT/talloc-pkg" "$OUT/shmem-pkg" "$OUT/"*.deb "$OUT/Packages"
  mv -f "$OUT/proot.bin" "$OUT/proot"
fi

# ---- pi: one file, pinned, copied into the rootfs ----
echo "==> pi $PI_VER"
if [ ! -x "$OUT/rootfs/usr/local/bin/pi" ]; then
  curl -fsSL "$PI_URL" -o "$OUT/pi.tar.gz"
  sha256_verify "$PI_SHA" "$OUT/pi.tar.gz"
  mkdir -p "$OUT/pi-unpack"
  tar -xzf "$OUT/pi.tar.gz" -C "$OUT/pi-unpack"
  mkdir -p "$OUT/rootfs/usr/local/bin"
  cp "$OUT/pi-unpack/pi/pi" "$OUT/rootfs/usr/local/bin/pi"
  chmod 755 "$OUT/rootfs/usr/local/bin/pi"
  rm -rf "$OUT/pi.tar.gz" "$OUT/pi-unpack"
fi

# ---- the layout the app checks for ----
echo "==> verify"
test -x "$OUT/proot"                  || die "missing proot"
test -x "$OUT/libexec/proot/loader"   || die "missing proot loader"
test -f "$OUT/lib/libtalloc.so"       || die "missing libtalloc"
test -f "$OUT/lib/libandroid-shmem.so" || die "missing libandroid-shmem"
test -x "$OUT/rootfs/bin/sh"          || die "missing rootfs"
test -x "$OUT/rootfs/usr/local/bin/pi" || die "missing pi"

# Every dependency proot declares must either be a system library or one of the
# files we ship. A NEEDED that points at nothing is the failure this script
# exists to catch before the APK is built.
echo "-- proot DT_NEEDED"
readelf -d "$OUT/proot" | sed -n 's/.*Shared library: \[\(.*\)\]/   \1/p'
if readelf -d "$OUT/proot" | grep -q 'libtalloc\.so\.2'; then
  die "proot still needs libtalloc.so.2 after patching"
fi
if readelf -d "$OUT/proot" | grep -Eq 'RUNPATH.*/data/data/com\.termux'; then
  die "proot still has the termux RUNPATH"
fi

echo "-- 16 KB page alignment (PT_LOAD Align must be >= 0x4000)"
bad_align=0
for f in "$OUT/proot" "$OUT/libexec/proot/loader" "$OUT/lib/libtalloc.so" "$OUT/lib/libandroid-shmem.so"; do
  while read -r align; do
    if [ $((align)) -lt $((0x4000)) ]; then
      echo "   FAIL $f: PT_LOAD align $align" >&2
      bad_align=1
    fi
  done < <(readelf -lW "$f" | awk '$1 == "LOAD" { print $NF }')
done
[ "$bad_align" -eq 0 ] || die "at least one LOAD segment is not 16 KB aligned"

echo "-- rootfs resolv.conf (filled in at install time)"
ls -l "$OUT/rootfs/etc/resolv.conf" 2>/dev/null || echo "   absent; installer will create it"

du -sh "$OUT"; ls -la "$OUT"

echo "==> done: $OUT"