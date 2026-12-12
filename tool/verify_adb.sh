#!/usr/bin/env bash
# Checks the shipped adb client and its NEEDED libraries before they reach an
# APK: AArch64, 16 KB PT_LOAD, and every non-system dependency present.
#
# usage: tool/verify_adb.sh [jniLibs-dir]
set -euo pipefail

DIR=${1:-android/app/src/main/jniLibs/arm64-v8a}
[ -f "$DIR/libadb.so" ] || { echo "missing $DIR/libadb.so" >&2; exit 1; }

SYSTEM=" libc.so libdl.so liblog.so libm.so libandroid.so libEGL.so libGLESv2.so libjnigraphics.so libstdc++.so libunwind.so linker64 "
is_system() { case "$SYSTEM" in *" $1 "*) return 0 ;; *) return 1 ;; esac; }
is_aarch64() { readelf -hW "$1" 2>/dev/null | grep -q 'AArch64'; }
is_16k() {
  readelf -lW "$1" 2>/dev/null |
    awk '/LOAD/ { a = $NF; if (a != "0x4000" && a != "0x10000") bad = 1 } END { exit bad ? 1 : 0 }'
}

fail=0
for f in "$DIR"/libadb.so "$DIR"/*.so; do
  [ "$f" = "$DIR/libadb.so" ] || [ -f "$f" ] || continue
  if ! is_aarch64 "$f"; then echo "$(basename "$f"): not AArch64" >&2; fail=1; fi
  if ! is_16k "$f"; then echo "$(basename "$f"): LOAD segment is not 16 KB aligned" >&2; fail=1; fi
  while read -r need; do
    is_system "$need" && continue
    [ -f "$DIR/$need" ] || { echo "$(basename "$f"): missing $need" >&2; fail=1; }
  done < <(readelf -dW "$f" | sed -n 's/.*NEEDED.*\[\(.*\)\]/\1/p')
done

[ "$fail" -eq 0 ] || exit 1
echo "adb payload verified: $(ls "$DIR" | grep -c '^lib.*\.so$') libraries, $(du -sh "$DIR" | cut -f1)"