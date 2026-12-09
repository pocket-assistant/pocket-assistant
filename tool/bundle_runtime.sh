#!/usr/bin/env bash
# Moves a fetched runtime into the app, where Android's rules decide the split:
#
#   jniLibs/arm64-v8a/libproot*.so   executable (the only place an app may exec)
#   assets/runtime/rootfs.bin        copied out on first run, then extracted
#   assets/runtime/pi                copied into the rootfs, then chmod-ed
#
#   bash ./tool/bundle_runtime.sh /tmp/rt3
#
# Neither destination is committed: they are 150 MB of third-party binaries.
set -euo pipefail

SRC="${1:?usage: bundle_runtime.sh <fetched runtime dir>}"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
JNI="$ROOT/android/app/src/main/jniLibs/arm64-v8a"
ASSETS="$ROOT/android/app/src/main/assets/runtime"

test -x "$SRC/proot" || { echo "no proot in $SRC (run tool/fetch_runtime.sh first)" >&2; exit 1; }
test -f "$SRC/lib/libtalloc.so" || { echo "no libtalloc in $SRC" >&2; exit 1; }
test -f "$SRC/lib/libandroid-shmem.so" || { echo "no libandroid-shmem in $SRC" >&2; exit 1; }
test -x "$SRC/rootfs/usr/local/bin/pi" || { echo "no pi in the rootfs" >&2; exit 1; }

mkdir -p "$JNI" "$ASSETS"

echo "==> executable payload"
# libproot.so is not a library: it is the proot program, renamed to satisfy the
# jniLibs/*.so rule. Its DT_NEEDED was retargeted to libtalloc.so at fetch time
# because both libraries ship flat beside it.
install -m 755 "$SRC/proot" "$JNI/libproot.so"
install -m 755 "$SRC/libexec/proot/loader" "$JNI/libproot-loader.so"
# loader32 is a 32-bit ARM ELF; arm64-v8a cannot load it and our rootfs/Pi are
# arm64, so it is not shipped. Shipping it only made the ABI mismatch look valid.
install -m 644 "$SRC/lib/libtalloc.so" "$JNI/libtalloc.so"
install -m 644 "$SRC/lib/libandroid-shmem.so" "$JNI/libandroid-shmem.so"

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
        # The target is absolute *inside the guest*, so resolve it against the
        # rootfs root, not the host directory this checkout happens to live in.
        inside = os.path.join(root, target.lstrip('/'))
        rel = os.path.relpath(inside, os.path.dirname(link))
        os.unlink(link)
        os.symlink(rel, link)
        rewritten += 1
print('absolute symlinks made relative:', rewritten)
# A relative link must still point inside the rootfs. A host-relative relpath
# silently climbs out of the tree and Android's toybox tar rejects it with
# "not under <dest>" at install time, which is exactly how this shipped once.
bad = 0
for dirpath, dirnames, filenames in os.walk(root):
    for name in dirnames + filenames:
        link = os.path.join(dirpath, name)
        if not os.path.islink(link):
            continue
        resolved = os.path.normpath(os.path.join(dirpath, os.readlink(link)))
        if resolved != root and not resolved.startswith(root + os.sep):
            print('symlink escapes rootfs:', os.path.relpath(link, root), '->', os.readlink(link))
            bad += 1
if bad:
    raise SystemExit(f'{bad} symlink(s) escape the rootfs')
print('symlinks verified inside rootfs')
PY

# Hard links are materialised rather than dereferenced: Android denies link()
# inside app data, so toybox tar cannot create them on the device, and
# --hard-dereference is GNU-only (macOS bsdtar rejects the build outright).
python3 - "$SRC/rootfs" <<'PY'
import os, shutil, sys
root = sys.argv[1]
seen = {}
copied = 0
for dirpath, dirnames, filenames in os.walk(root):
    for name in filenames:
        path = os.path.join(dirpath, name)
        try:
            st = os.lstat(path)
        except OSError:
            continue
        if not os.path.stat.S_ISREG(st.st_mode) or st.st_nlink <= 1:
            continue
        key = (st.st_dev, st.st_ino)
        if key in seen:
            os.unlink(path)
            shutil.copyfile(seen[key], path)
            shutil.copymode(seen[key], path)
            copied += 1
        else:
            seen[key] = path
print('hard links materialised:', copied)
PY

( cd "$SRC/rootfs" && tar -czf "$ASSETS/rootfs.bin" --exclude=usr/local/bin/pi . )
install -m 644 "$SRC/rootfs/usr/local/bin/pi" "$ASSETS/pi"

echo "==> verify"
bash "$ROOT/tool/verify_runtime.sh" "$JNI"

echo "==> sizes"
du -sh "$JNI" "$ASSETS"
ls -la "$JNI" "$ASSETS"
