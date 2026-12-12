#!/usr/bin/env bash
# Copies the adb client and its libraries into jniLibs so Android extracts them
# to nativeLibraryDir. adb is renamed libadb.so because only lib*.so is packed.
#
# usage: tool/bundle_adb.sh [payload-dir]
set -euo pipefail

SRC=${1:-/tmp/rt-adb}
DEST=android/app/src/main/jniLibs/arm64-v8a
[ -x "$SRC/adb/adb" ] || { echo "no adb payload in $SRC/adb" >&2; exit 1; }

mkdir -p "$DEST"
cp "$SRC/adb/adb" "$DEST/libadb.so"
chmod 755 "$DEST/libadb.so"
for lib in "$SRC/adb"/*.so; do cp "$lib" "$DEST/"; done

# The script is committed without an exec bit; bash is always available.
bash "$(dirname "$0")/verify_adb.sh" "$DEST"