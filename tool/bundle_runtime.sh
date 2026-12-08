#!/usr/bin/env bash
# Moves a fetched runtime into the app, where Android's rules decide the split:
#
#   jniLibs/arm64-v8a/libproot*.so   executable (the only place an app may exec)
#   assets/runtime/rootfs.tar.gz     copied out on first run, then extracted
#   assets/runtime/pi                copied into the rootfs, then chmod-ed
#
#   ./tool/bundle_runtime.sh /tmp/rt3
#
# Neither destination is committed: they are 150 MB of third-party binaries.
set -euo pipefail

SRC="${1:?usage: bundle_runtime.sh <fetched runtime dir>}"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
JNI="$ROOT/android/app/src/main/jniLibs/arm64-v8a"
ASSETS="$ROOT/android/app/src/main/assets/runtime"

test -x "$SRC/proot" || { echo "no proot in $SRC (run tool/fetch_runtime.sh first)" >&2; exit 1; }
test -x "$SRC/rootfs/usr/local/bin/pi" || { echo "no pi in the rootfs" >&2; exit 1; }

mkdir -p "$JNI" "$ASSETS"

echo "==> executable payload"
install -m 755 "$SRC/proot" "$JNI/libproot.so"
install -m 755 "$SRC/libexec/proot/loader" "$JNI/libproot-loader.so"
install -m 755 "$SRC/libexec/proot/loader32" "$JNI/libproot-loader32.so"
install -m 644 "$SRC/lib/libtalloc.so.2.5.0" "$JNI/libtalloc.so"

echo "==> rootfs"
# Pi is shipped beside the rootfs rather than inside it: two files that can be
# verified separately beats one blob that cannot.
# toybox tar on Android refuses to create a symlink whose target is absolute and
# outside the destination, and Ubuntu's rootfs is full of them (/var/lock ->
# /run/lock, /etc/alternatives -> /usr/bin/...). Rewriting them relative is what
# they mean inside a rootfs anyway, and it makes extraction a plain untar.
python3 - "$SRC/rootfs" <<'PY'
import os, sys
root = sys.argv[1]
rewritten = 0
for dirpath, dirnames, filenames in os.walk(root):
    for name in dirnames + filenames:
        link = os.path.join(dirpath, name)
        if not os.path.islink(link):
            continue
        target = os.readlink(link)
        if not target.startswith('/'):
            continue
        rel = os.path.relpath(target, os.path.dirname(link))
        os.unlink(link)
        os.symlink(rel, link)
        rewritten += 1
print('absolute symlinks made relative:', rewritten)
PY

( cd "$SRC/rootfs" && tar -czf "$ASSETS/rootfs.bin" --exclude=usr/local/bin/pi . )
install -m 644 "$SRC/rootfs/usr/local/bin/pi" "$ASSETS/pi"

echo "==> sizes"
du -sh "$JNI" "$ASSETS"
ls -la "$ASSETS"
