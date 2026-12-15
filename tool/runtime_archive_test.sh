#!/usr/bin/env bash
# Dry-run of runtime_archive.sh's owner walk: a throwaway git repo, a local fake
# release host, and the sidecars a real release would serve. No network, no
# GitHub, no payload.
#
#   bash ./tool/runtime_archive_test.sh
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
for needed in curl git python3 sha256sum; do
  command -v "$needed" >/dev/null || { echo "$needed is required" >&2; exit 1; }
done

work="$(mktemp -d)"
repo="$work/repo"
serve="$work/serve"
log="$work/log"
mkdir -p "$repo/tool" "$repo/runtime" "$repo/android/app/src/main/assets" "$serve"

server_pid=""
cleanup() {
  if [ -n "$server_pid" ]; then kill "$server_pid" 2>/dev/null || true; fi
  rm -rf "$work"
}
trap cleanup EXIT

cat > "$work/server.py" <<'PY'
import http.server, os, sys
class Handler(http.server.SimpleHTTPRequestHandler):
    def __init__(self, *args, **kwargs):
        super().__init__(*args, directory=sys.argv[1], **kwargs)
    def log_message(self, *args):
        pass
    def do_GET(self):
        # GitHub answers a release download with a 302 to its asset host; a
        # "runtime.json.302" sibling stands in for that asset.
        if self.path.endswith("/runtime.json") and os.path.exists(self.directory + self.path + ".302"):
            self.send_response(302)
            self.send_header("Location", self.path + ".302")
            self.send_header("Content-Length", "0")
            self.end_headers()
            return
        super().do_GET()
server = http.server.HTTPServer(("127.0.0.1", 0), Handler)
print(server.server_address[1], flush=True)
server.serve_forever()
PY
python3 "$work/server.py" "$serve" > "$work/port" 2>/dev/null &
server_pid=$!
for _ in $(seq 100); do
  [ -s "$work/port" ] && break
  sleep 0.1
done
base="http://127.0.0.1:$(head -1 "$work/port")"

fail() {
  echo "FAIL: $*" >&2
  echo "--- last run of runtime_archive.sh ---" >&2
  cat "$log" >&2
  exit 1
}
pass() { echo "ok: $*"; }

cp "$ROOT/tool/runtime_archive.sh" "$repo/tool/"
printf '{"pi":{"version":"1"},"rootfs":{"version":"1"}}\n' > "$repo/runtime/pins.json"
canonical_pins() {
  python3 - "$1" <<'PY'
import hashlib, json, sys
raw = open(sys.argv[1], 'rb').read()
def strip(value):
    if isinstance(value, dict):
        return {k: strip(v) for k, v in value.items() if not k.startswith('_')}
    if isinstance(value, list):
        return [strip(v) for v in value]
    return value
canon = json.dumps(strip(json.loads(raw)), sort_keys=True, separators=(',', ':')).encode()
print(hashlib.sha256(canon).hexdigest()[:12])
PY
}
pins="$(canonical_pins "$repo/runtime/pins.json")"
legacy_pins="$(sha256sum "$repo/runtime/pins.json" | cut -c1-12)"

seed() {
  mkdir -p "$repo/android/app/src/main/assets/runtime"
  printf 'rootfs' > "$repo/android/app/src/main/assets/runtime/rootfs.bin"
  printf 'pi' > "$repo/android/app/src/main/assets/runtime/pi"
}
run_tag() {
  seed
  ( cd "$repo" && RELEASE_TAG="$1" RUNTIME_BASE_URL="$base" bash tool/runtime_archive.sh ) > "$log" 2>&1
}

git -C "$repo" init -q
tag() {
  GIT_AUTHOR_DATE="$2" GIT_COMMITTER_DATE="$2" \
    git -C "$repo" -c user.name=test -c user.email=test@example.com commit -q --allow-empty -m "$1"
  git -C "$repo" tag "$1"
}
tag v0.1.0-pre+1 2026-01-01T00:00:00
tag v0.1.0-pre+5 2026-01-02T00:00:00
tag v0.1.0-pre+9 2026-01-03T00:00:00
tag v0.2.0        2026-01-04T00:00:00
tag v0.3.0-pre+1  2026-01-05T00:00:00
tag v0.3.0-pre+2  2026-01-06T00:00:00
tag v0.4.0        2026-01-07T00:00:00
tag v9.9.9        2026-01-08T00:00:00
tag v0.5.0        2026-01-09T00:00:00
tag v0.6.0-pre+1  2026-01-10T00:00:00

# A published sidecar: url, sha256 and size of the tar that release serves.
sidecar() { # file url tar
  printf '{"url":"%s","sha256":"%s","size":%s,"pins":"%s"}\n' \
    "$2" "$(sha256sum "$3" | cut -d' ' -f1)" "$(stat -c %s "$3")" "$pins" > "$1"
}
publish() { # tag (the tar dist/ built for it)
  mkdir -p "$serve/$1"
  cp "$repo/dist/runtime-$1.tar.gz" "$serve/$1/"
  cp "$repo/dist/runtime.json" "$serve/$1/runtime.json"
}
url_of() { sed -n 's/.*"url":"\([^"]*\)".*/\1/p' "$repo/dist/runtime.json"; }
pins_of() { sed -n 's/.*"pins":"\([^"]*\)".*/\1/p' "$repo/dist/runtime.json"; }
asset_says() { grep -qx "RUNTIME_ASSET=$1" "$log"; }

# A tar with no sidecar that matches it cannot be rebuilt (gzip is not
# reproducible), so the run must refuse instead of overwriting an owner.
mkdir -p "$serve/v9.9.9"
printf 'foreign' > "$serve/v9.9.9/runtime-v9.9.9.tar.gz"
printf '{"url":"%s/v9.9.9/runtime-v9.9.9.tar.gz","sha256":"%s","size":7,"pins":"000000000000"}\n' \
  "$base" "$(printf 'a%.0s' {1..64})" > "$serve/v9.9.9/runtime.json"
if run_tag v9.9.9; then
  fail "a release with an unclaimed payload asset must not overwrite it"
fi
[ ! -e "$repo/dist/runtime-v9.9.9.tar.gz" ] ||
  fail "v9.9.9 was written despite the published asset"
grep -q 'but no runtime.json that matches it' "$log" || fail "the guard did not explain itself"
rm -rf "$serve/v9.9.9"
pass "an unknown owner refuses to overwrite the published tar"

# Nothing published yet: a pre-release becomes the owner.
run_tag v0.1.0-pre+1 || fail "the first owner run failed"
[ -f "$repo/dist/runtime-v0.1.0-pre+1.tar.gz" ] || fail "no tar was built"
[ "$(url_of)" = "$base/v0.1.0-pre+1/runtime-v0.1.0-pre+1.tar.gz" ] ||
  fail "the sidecar points at $(url_of)"
[ "$(pins_of)" = "$pins" ] || fail "the sidecar pins are wrong"
asset_says "dist/runtime-v0.1.0-pre+1.tar.gz" || fail "RUNTIME_ASSET was not reported"
[ ! -d "$repo/android/app/src/main/assets/runtime" ] || fail "assets/runtime was left in place"
cmp -s "$repo/dist/runtime.json" "$repo/android/app/src/main/assets/runtime.json" ||
  fail "the APK got a different sidecar"
publish v0.1.0-pre+1
pass "a pre-release with no owner publishes its own copy"

# A newer sidecar whose tar 404s is not an owner; the next match is used.
mkdir -p "$serve/v0.1.0-pre+5"
sed "s#v0.1.0-pre+1#v0.1.0-pre+5#g" "$repo/dist/runtime.json" \
  > "$serve/v0.1.0-pre+5/runtime.json"
run_tag v0.1.0-pre+9 || fail "the reuse run failed"
[ "$(url_of)" = "$base/v0.1.0-pre+1/runtime-v0.1.0-pre+1.tar.gz" ] ||
  fail "reused $(url_of) instead of the newest live owner"
asset_says "" || fail "a reuse run must not report an asset to upload"
[ ! -e "$repo/dist/runtime-v0.1.0-pre+9.tar.gz" ] || fail "a reuse run built a tar"
pass "a sidecar with a dead tar is skipped"

# A stable never reuses a pre-release copy.
run_tag v0.2.0 || fail "the stable run failed"
[ "$(url_of)" = "$base/v0.2.0/runtime-v0.2.0.tar.gz" ] ||
  fail "a stable reused $(url_of)"
asset_says "dist/runtime-v0.2.0.tar.gz" || fail "the stable did not report its tar"
publish v0.2.0
pass "a stable publishes its own copy rather than reusing a pre-release"

# A pre-release prefers the stable owner over a newer pre-release owner.
mkdir -p "$serve/v0.3.0-pre+1"
cp "$repo/dist/runtime-v0.2.0.tar.gz" "$serve/v0.3.0-pre+1/runtime-v0.3.0-pre+1.tar.gz"
sidecar "$serve/v0.3.0-pre+1/runtime.json" \
  "$base/v0.3.0-pre+1/runtime-v0.3.0-pre+1.tar.gz" \
  "$serve/v0.3.0-pre+1/runtime-v0.3.0-pre+1.tar.gz"
run_tag v0.3.0-pre+2 || fail "the pre-release run failed"
[ "$(url_of)" = "$base/v0.2.0/runtime-v0.2.0.tar.gz" ] ||
  fail "a pre-release reused $(url_of) instead of the stable owner"
pass "a pre-release prefers the stable owner"

# A stable ignores newer pre-release owners and reuses the newest stable.
run_tag v0.4.0 || fail "the second stable run failed"
[ "$(url_of)" = "$base/v0.2.0/runtime-v0.2.0.tar.gz" ] ||
  fail "a stable reused $(url_of) instead of the stable owner"
pass "a stable reuses the newest stable owner"

# The real host redirects a release download to its asset host. A sidecar that
# only arrives through the redirect must still be found, or every build decides
# it owns a new 142 MB copy.
mkdir -p "$serve/v0.5.0"
cp "$repo/dist/runtime-v0.2.0.tar.gz" "$serve/v0.5.0/runtime-v0.5.0.tar.gz"
sidecar "$serve/v0.5.0/runtime.json.302" \
  "$base/v0.5.0/runtime-v0.5.0.tar.gz" \
  "$serve/v0.5.0/runtime-v0.5.0.tar.gz"
[ -z "$(curl -fsS --max-time 15 "$base/v0.5.0/runtime.json" 2>/dev/null || true)" ] ||
  fail "the fake host did not redirect the sidecar"
[ "$(curl -fLsS --max-time 15 "$base/v0.5.0/runtime.json" 2>/dev/null)" = \
  "$(cat "$serve/v0.5.0/runtime.json.302")" ] || fail "the redirect was not followed"
run_tag v0.6.0-pre+1 || fail "the redirect run failed"
[ "$(url_of)" = "$base/v0.5.0/runtime-v0.5.0.tar.gz" ] ||
  fail "reused $(url_of) instead of the owner behind the redirect"
asset_says "" || fail "a reuse run must not report an asset to upload"
[ ! -e "$repo/dist/runtime-v0.6.0-pre+1.tar.gz" ] || fail "a reuse run built a tar"
pass "a sidecar behind a release redirect is found and reused"

# A sidecar from the old whole-file scheme still names the owner, and reusing
# it keeps its "pins" (phones compare it against the installed record) while
# adding the canonical identity for later builds.
tag v0.7.0 2026-01-11T00:00:00
mkdir -p "$serve/v0.7.0"
cp "$repo/dist/runtime-v0.2.0.tar.gz" "$serve/v0.7.0/runtime-v0.7.0.tar.gz"
printf '{"url":"%s/v0.7.0/runtime-v0.7.0.tar.gz","sha256":"%s","size":%s,"pins":"%s"}\n' \
  "$base" "$(sha256sum "$serve/v0.7.0/runtime-v0.7.0.tar.gz" | cut -d' ' -f1)" \
  "$(stat -c %s "$serve/v0.7.0/runtime-v0.7.0.tar.gz")" "$legacy_pins" \
  > "$serve/v0.7.0/runtime.json"
tag v0.8.0 2026-01-12T00:00:00
run_tag v0.8.0 || fail "the legacy-sidecar run failed"
[ "$(url_of)" = "$base/v0.7.0/runtime-v0.7.0.tar.gz" ] ||
  fail "reused $(url_of) instead of the legacy owner"
asset_says "" || fail "a legacy reuse must not publish a tar"
grep -q "\"pins\":\"$legacy_pins\"" "$repo/dist/runtime.json" ||
  fail "pins changed on reuse"
grep -q "\"pins_canonical\":\"$pins\"" "$repo/dist/runtime.json" ||
  fail "pins_canonical was not added"
pass "a legacy whole-file pins sidecar is still reused"

# Editing the pins file's note must not make the release claim a new payload.
mkdir -p "$serve/v0.8.0"
cp "$serve/v0.7.0/runtime-v0.7.0.tar.gz" "$serve/v0.8.0/runtime-v0.8.0.tar.gz"
cp "$repo/dist/runtime.json" "$serve/v0.8.0/runtime.json"
printf '{"_comment":"edited note","pi":{"version":"1"},"rootfs":{"version":"1"}}\n' \
  > "$repo/runtime/pins.json"
[ "$(canonical_pins "$repo/runtime/pins.json")" = "$pins" ] ||
  fail "a comment edit changed the canonical pins"
tag v0.9.0 2026-01-13T00:00:00
run_tag v0.9.0 || fail "the comment-edit run failed"
[ "$(url_of)" = "$base/v0.7.0/runtime-v0.7.0.tar.gz" ] ||
  fail "a comment edit changed the owner to $(url_of)"
asset_says "" || fail "a comment edit published another tar"
pass "a comment edit in pins.json does not change the payload identity"

echo "all owner-walk cases passed"
