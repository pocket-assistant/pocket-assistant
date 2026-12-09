#!/usr/bin/env bash
# Checks the executable payload the APK will actually ship.
#
#   bash ./tool/verify_runtime.sh                      # android/app/src/main/jniLibs/arm64-v8a
#   bash ./tool/verify_runtime.sh /tmp/rt/jniLibs
#
# Three failures are cheap to catch here and expensive to catch on a phone:
#
#   1. a DT_NEEDED that names a library we do not ship and Android does not
#      provide (proot shipped as libproot.so while its NEEDED still said
#      libtalloc.so.2, so the linker failed before main);
#   2. an ELF of the wrong machine for the ABI directory (a 32-bit loader in
#      arm64-v8a);
#   3. PT_LOAD segments aligned below 16 KB, which Android 17 devices with
#      16 KB pages refuse to map.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DIR="${1:-$ROOT/android/app/src/main/jniLibs/arm64-v8a}"

die() { echo "verify_runtime: $*" >&2; exit 1; }

command -v readelf >/dev/null 2>&1 || die "readelf is required (apt-get install binutils)"
[ -d "$DIR" ] || die "no such directory: $DIR"

# Android's linker always provides these; anything else must be next to the
# binary (RUNPATH=$ORIGIN) or the executable will not start.
SYSTEM_LIBS=" libc.so libdl.so liblog.so libm.so libstdc++.so libz.so libunwind.so libandroid.so linker64 "
is_system() { case "$SYSTEM_LIBS" in *" $1 "*) return 0 ;; *) return 1 ;; esac; }

FILES="libproot.so libproot-loader.so libtalloc.so libandroid-shmem.so"
for f in $FILES; do
  [ -f "$DIR/$f" ] || die "missing $DIR/$f"
done

status=0
for f in $FILES; do
  path="$DIR/$f"
  echo "== $f"
  machine="$(readelf -hW "$path" | awk -F: '/Machine:/{gsub(/^ +| +$/, "", $2); print $2}')"
  class="$(readelf -hW "$path" | awk -F: '/Class:/{gsub(/^ +| +$/, "", $2); print $2}')"
  echo "   $class, $machine"
  if [ "$machine" != "AArch64" ]; then
    echo "   FAIL: not AArch64; arm64-v8a requires 64-bit ARM" >&2
    status=1
  fi

  needed="$(readelf -dW "$path" | sed -n 's/.*Shared library: \[\(.*\)\]/\1/p')"
  if [ -n "$needed" ]; then
    for lib in $needed; do
      if is_system "$lib"; then
        echo "   NEEDED $lib (system)"
      elif [ -f "$DIR/$lib" ]; then
        echo "   NEEDED $lib (bundled)"
      else
        echo "   FAIL: NEEDED $lib is neither bundled nor a system library" >&2
        status=1
      fi
    done
  fi

  # Only proot is a dynamic executable; libraries and the loader are ELF too.
  bad=0
  min=999999
  while read -r align; do
    a=$((align))
    [ "$a" -lt "$min" ] && min=$a
    [ "$a" -lt $((0x4000)) ] && bad=1
  done < <(readelf -lW "$path" | awk '$1 == "LOAD" { print $NF }')
  if [ "$bad" -ne 0 ]; then
    echo "   FAIL: a PT_LOAD segment is aligned below 16 KB (min $min); Android 17 cannot map it" >&2
    status=1
  else
    echo "   16 KB pages: ok (min PT_LOAD align $(printf '0x%x' "$min"))"
  fi
done

[ "$status" -eq 0 ] || die "the payload will not run on an arm64 Android device"
echo "==> executable payload looks startable"