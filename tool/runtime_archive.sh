#!/usr/bin/env bash
# The runtime payload ships inside the app release that first needs it, as
# `runtime-v<tag>.tar.gz` beside a `runtime.json` sidecar, so every APK carries
# a 300-byte manifest instead of 150 MB:
#
#   RELEASE_TAG=v0.12.0 bash ./tool/runtime_archive.sh
#
# Reads what tool/bundle_runtime.sh just wrote to android/app/src/main/assets/
# runtime, writes dist/runtime.json (the copy the app ships is
# assets/runtime.json), and always deletes the bundled directory so the APK
# build cannot pick it up.
#
# A payload is identified by what it pins, not by the tar's sha256 (gzip output
# is not byte-reproducible) and not by the pins file's comments: the identity is
# a canonical hash of runtime/pins.json with top-level "_" keys (notes) omitted,
# so editing a comment never makes a release publish another 142 MB copy. A
# sidecar from before this rule carries the old whole-file hash in "pins";
# reusing it adds "pins_canonical" while keeping "pins" so phones that installed
# that payload do not see a spurious runtime update. The first release that
# publishes a payload owns it, and later releases with the same pins reuse it:
#
#   stable       reuse the newest stable owner, else publish its own copy
#   pre-release  reuse a stable owner, else the newest pre-release owner,
#                else publish its own copy
#
# Discovery walks git tags newest-first and reads each release's runtime.json
# over plain HTTPS (no API, no token); a sidecar whose pins match and whose tar
# still answers HEAD is an owner. Nothing is published here: the workflow
# uploads $RUNTIME_ASSET and dist/runtime.json before the APK, and only the
# owner's release ever writes that tar.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
ASSETS="$ROOT/android/app/src/main/assets"
PAYLOAD="$ASSETS/runtime"
OUT="$ROOT/dist"
REPO="${REPO:-pocket-assistant/pocket-assistant}"
BASE_URL="${RUNTIME_BASE_URL:-https://github.com/$REPO/releases/download}"
TAG_WALK_LIMIT="${TAG_WALK_LIMIT:-50}"

RELEASE_TAG="${RELEASE_TAG:?set RELEASE_TAG to the release this build publishes, e.g. v0.12.0}"
RELEASE_TAG="v${RELEASE_TAG#v}"
asset="runtime-$RELEASE_TAG.tar.gz"

test -f "$PAYLOAD/rootfs.bin" || { echo "no rootfs.bin in $PAYLOAD (run tool/bundle_runtime.sh first)" >&2; exit 1; }
test -f "$PAYLOAD/pi" || { echo "no pi in $PAYLOAD" >&2; exit 1; }

read -r pins legacy_pins < <(python3 - "$ROOT/runtime/pins.json" <<'PY'
import hashlib, json, sys
raw = open(sys.argv[1], 'rb').read()
def strip(value):
    if isinstance(value, dict):
        return {k: strip(v) for k, v in value.items() if not k.startswith('_')}
    if isinstance(value, list):
        return [strip(v) for v in value]
    return value
canonical = json.dumps(strip(json.loads(raw)), sort_keys=True, separators=(',', ':')).encode()
print(hashlib.sha256(canonical).hexdigest()[:12], hashlib.sha256(raw).hexdigest()[:12])
PY
)
mkdir -p "$OUT"

# A release's published sidecar, or empty when that release never published one.
# GitHub answers a release download with a 302 to its asset host; -L follows it,
# or the body is empty and every release looks like it owns a new payload.
fetch_sidecar() {
  curl -fLsS --max-time 15 "$BASE_URL/$1/runtime.json" 2>/dev/null || true
}
pins_of() {
  printf '%s' "$1" | sed -n 's/.*"pins"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p'
}
canonical_of() {
  printf '%s' "$1" | sed -n 's/.*"pins_canonical"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p'
}
url_of() {
  printf '%s' "$1" | sed -n 's/.*"url"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p'
}
# A sidecar is an owner only when it is this build's payload and its tar is
# still downloadable: a deleted release or a half-finished upload is not one.
reusable() {
  local json="$1" url account
  [ -n "$json" ] || return 1
  account="$(canonical_of "$json")"
  if [ -n "$account" ]; then
    [ "$account" = "$pins" ] || return 1
  else
    [ "$(pins_of "$json")" = "$pins" ] || [ "$(pins_of "$json")" = "$legacy_pins" ] || return 1
  fi
  url="$(url_of "$json")"
  [ -n "$url" ] || return 1
  curl -fsSI -L --max-time 15 -o /dev/null "$url" 2>/dev/null
}

is_pre=0
case "$RELEASE_TAG" in *-pre+*) is_pre=1 ;; esac

mapfile -t tags < <(git -C "$ROOT" tag --list 'v*' --sort=-creatordate | head -n "$TAG_WALK_LIMIT")

owner=""
owner_json=""
pre_owner=""
pre_json=""
for candidate in "${tags[@]}"; do
  json="$(fetch_sidecar "$candidate")"
  reusable "$json" || continue
  case "$candidate" in
    *-pre+*)
      # A stable only reuses stables; a pre-release falls back to one. Keep
      # looking for a stable before settling for this.
      if [ -z "$pre_owner" ] && [ "$is_pre" = 1 ]; then
        pre_owner="$candidate"
        pre_json="$json"
      fi
      ;;
    *)
      owner="$candidate"
      owner_json="$json"
      break
      ;;
  esac
done
if [ -z "$owner" ] && [ "$is_pre" = 1 ]; then
  owner="$pre_owner"
  owner_json="$pre_json"
fi

runtime_asset=""
if [ -n "$owner" ]; then
  echo "==> $owner already publishes payload $pins"
  if [ -n "$(canonical_of "$owner_json")" ]; then
    printf '%s\n' "$owner_json" > "$OUT/runtime.json"
  else
    # Keep the old "pins" value: phones that installed that payload compare it
    # with the manifest's pins and must not see a spurious runtime update.
    python3 - "$owner_json" "$pins" > "$OUT/runtime.json" <<'PY'
import json, sys
data = json.loads(sys.argv[1])
data["pins_canonical"] = sys.argv[2]
sys.stdout.write(json.dumps(data, separators=(",", ":")) + "\n")
PY
  fi
  cat "$OUT/runtime.json"
else
  echo "==> $RELEASE_TAG owns payload $pins ($asset)"
  published="$BASE_URL/$RELEASE_TAG/$asset"
  if curl -fsSI -L --max-time 15 -o /dev/null "$published" 2>/dev/null; then
    echo "$RELEASE_TAG already carries $asset but no runtime.json that matches it." >&2
    echo "The tar is not reproducible, so it cannot be rebuilt. Cut a new tag." >&2
    exit 1
  fi
  # The contents, not the directory: the app untars it and expects rootfs.bin
  # and pi at the top of the staging dir.
  tar -czf "$OUT/$asset" -C "$PAYLOAD" .
  sha="$(sha256sum "$OUT/$asset" | cut -d' ' -f1)"
  size="$(stat -c %s "$OUT/$asset")"
  printf '{"url":"%s","sha256":"%s","size":%s,"pins":"%s"}\n' \
    "$published" "$sha" "$size" "$pins" > "$OUT/runtime.json"
  cat "$OUT/runtime.json"
  du -h "$OUT/$asset"
  runtime_asset="dist/$asset"
fi

# The APK only needs the manifest. Leaving the payload here is how 147 MB got
# packaged into every release build.
install -m 644 "$OUT/runtime.json" "$ASSETS/runtime.json"
rm -rf "$PAYLOAD"
test ! -e "$PAYLOAD"

echo "RUNTIME_ASSET=$runtime_asset"
if [ -n "${GITHUB_ENV:-}" ]; then
  echo "RUNTIME_ASSET=$runtime_asset" >> "$GITHUB_ENV"
fi
