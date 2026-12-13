#!/usr/bin/env bash
# Ships the runtime payload as its own release asset, so the APK carries a
# 300-byte manifest instead of 147 MB:
#
#   bash ./tool/runtime_archive.sh
#
# Reads what tool/bundle_runtime.sh just wrote to android/app/src/main/assets/
# runtime, writes dist/runtime.tar.gz and dist/runtime.json (the copy the app
# ships is assets/runtime.json), and deletes the bundled directory so the APK
# build cannot pick it up. One release per payload, tagged by pins.json, so a
# rebuild with the same pins reuses it instead of uploading again.
#
# Publishing needs GH_TOKEN; without one the archive is still written and the
# step just reports what it would have tagged.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
ASSETS="$ROOT/android/app/src/main/assets"
PAYLOAD="$ASSETS/runtime"
OUT="$ROOT/dist"
REPO="pocket-assistant/pocket-assistant"

test -f "$PAYLOAD/rootfs.bin" || { echo "no rootfs.bin in $PAYLOAD (run tool/bundle_runtime.sh first)" >&2; exit 1; }
test -f "$PAYLOAD/pi" || { echo "no pi in $PAYLOAD" >&2; exit 1; }

mkdir -p "$OUT"
pins="$(sha256sum "$ROOT/runtime/pins.json" | cut -c1-12)"
tag="runtime-$pins"
url="https://github.com/$REPO/releases/download/$tag/runtime.tar.gz"

echo "==> archive $tag"
# The contents, not the directory: the app untars it and expects rootfs.bin and
# pi at the top of the staging dir.
tar -czf "$OUT/runtime.tar.gz" -C "$PAYLOAD" .
sha="$(sha256sum "$OUT/runtime.tar.gz" | cut -d' ' -f1)"
size="$(stat -c %s "$OUT/runtime.tar.gz")"
printf '{"url":"%s","sha256":"%s","size":%s,"pins":"%s"}\n' \
  "$url" "$sha" "$size" "$pins" > "$OUT/runtime.json"
cat "$OUT/runtime.json"
du -h "$OUT/runtime.tar.gz"

# The APK only needs the manifest. Leaving the payload here is how 147 MB got
# packaged into every release build.
install -m 644 "$OUT/runtime.json" "$ASSETS/runtime.json"
rm -rf "$PAYLOAD"
test ! -e "$PAYLOAD"

if [ -z "${GH_TOKEN:-}" ]; then
  echo "==> GH_TOKEN unset: did not publish $tag"
  exit 0
fi
if gh release view "$tag" -R "$REPO" --json assets -q '.assets[].name' \
    2>/dev/null | grep -qx 'runtime.tar.gz'; then
  echo "==> $tag is already published"
  exit 0
fi
echo "==> publishing $tag"
# Pre-release so it never becomes GitHub's "latest", which the stable updater
# reads. It is not an app build and carries no version.json.
gh release view "$tag" -R "$REPO" >/dev/null 2>&1 || gh release create "$tag" -R "$REPO" \
  --prerelease --title "$tag" \
  --notes "Runtime payload. Pinned by runtime/pins.json; the app downloads this once on first install."
# Clobber: a run that died between create and upload must still end up complete.
gh release upload "$tag" -R "$REPO" --clobber "$OUT/runtime.tar.gz" "$OUT/runtime.json"