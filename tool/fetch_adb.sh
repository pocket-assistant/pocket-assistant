#!/usr/bin/env bash
# Fetches the host-side adb client and its Termux libraries for the Developer
# Tools spike. adb runs as the app (not in the guest), so its ADB key can stay
# app-side; see lib/devtools/adb_bridge.dart.
#
# usage: tool/fetch_adb.sh [output-dir]
set -euo pipefail

OUT=${1:-/tmp/rt-adb}
TERMUX="https://packages.termux.dev/apt/termux-main"
PACKAGES="$TERMUX/dists/stable/main/binary-aarch64/Packages"

mkdir -p "$OUT/debs" "$OUT/pkg" "$OUT/adb"
curl -fsSL "$PACKAGES" -o "$OUT/Packages"

python3 - "$OUT" "$TERMUX" <<'PY'
import os, re, shutil, subprocess, sys
from collections import deque

out, termux = sys.argv[1], sys.argv[2].rstrip('/')

def parse_index(path):
    pkgs = {}
    for block in open(path).read().split('\n\n'):
        d = {}
        for line in block.splitlines():
            if ': ' in line:
                k, v = line.split(': ', 1)
                d[k] = v
        if 'Package' in d:
            pkgs[d['Package']] = d
    return pkgs

pkgs = parse_index(os.path.join(out, 'Packages'))

def deps(name):
    seen, q = set(), deque([name])
    while q:
        n = q.popleft()
        if n in seen:
            continue
        seen.add(n)
        p = pkgs.get(n)
        if not p:
            continue
        for dep in p.get('Depends', '').split(','):
            dep = dep.strip().split(' ')[0].split('(')[0]
            if dep and dep not in seen:
                q.append(dep)
    return seen

for name in sorted(deps('android-tools')):
    p = pkgs.get(name)
    if not p:
        sys.exit('missing termux package metadata for %s' % name)
    deb = os.path.join(out, 'debs', name + '.deb')
    if not os.path.exists(deb):
        subprocess.run(['curl', '-fsSL', '-o', deb, termux + '/' + p['Filename']], check=True)
    dest = os.path.join(out, 'pkg', name)
    if not os.path.exists(dest):
        subprocess.run(['dpkg-deb', '-x', deb, dest], check=True)

# Every library the packages provide, indexed by SONAME as well as filename.
libs = {}
for root, _dirs, files in os.walk(os.path.join(out, 'pkg')):
    if os.path.basename(root) != 'lib':
        continue
    for f in files:
        if not (f.startswith('lib') and '.so' in f):
            continue
        path = os.path.join(root, f)
        if not os.path.isfile(path):
            continue
        soname = f
        for line in subprocess.run(['readelf', '-dW', path], capture_output=True, text=True).stdout.splitlines():
            if 'SONAME' in line:
                soname = line.split('[')[1].split(']')[0]
        libs[soname] = path
        libs.setdefault(f, path)

adb = os.path.join(out, 'pkg', 'android-tools', 'data/data/com.termux/files/usr/bin/adb')
if not os.path.exists(adb):
    sys.exit('adb binary not found in android-tools')

SYSTEM = {
    'libc.so','libdl.so','liblog.so','libm.so','libandroid.so','libEGL.so',
    'libGLESv2.so','libjnigraphics.so','libstdc++.so','libunwind.so','linker64',
}

def needed(path):
    return [l.split('[')[1].split(']')[0]
            for l in subprocess.run(['readelf', '-dW', path], capture_output=True, text=True).stdout.splitlines()
            if 'NEEDED' in l]

# Walk the NEEDED closure from adb; copy only what it actually loads.
seen, q = {adb: adb}, deque([adb])
rename = {'libz.so.1': 'libz.so', 'libzstd.so.1': 'libzstd.so'}
payload = {}
while q:
    path = q.popleft()
    for name in needed(path):
        if name in SYSTEM or name in seen:
            continue
        src = libs.get(name)
        if not src:
            sys.exit('missing library %s needed by %s' % (name, os.path.basename(path)))
        target = rename.get(name, os.path.basename(src))
        seen[name] = src
        payload[target] = src
        q.append(src)

dest = os.path.join(out, 'adb')
for name, src in payload.items():
    shutil.copy2(src, os.path.join(dest, name))
shutil.copy2(adb, os.path.join(dest, 'adb'))
os.chmod(os.path.join(dest, 'adb'), 0o755)

# jniLibs only ships lib*.so, so zlib/zstd are renamed and their NEEDED strings
# retargeted. RUNPATH points at Termux's prefix; the app sets LD_LIBRARY_PATH.
files = [os.path.join(dest, f) for f in os.listdir(dest)]
for path in files:
    subprocess.run(['patchelf', '--remove-rpath', path], check=True)
    for old, new in rename.items():
        subprocess.run(['patchelf', '--replace-needed', old, new, path], check=True)

total = sum(os.path.getsize(f) for f in files)
print('adb payload: %d files, %.1f MB' % (len(files), total / 1024 / 1024))
PY