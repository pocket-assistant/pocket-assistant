#!/usr/bin/env bash
# Persistent raw adb from this LA container to the phone over userspace Tailscale.
#
# There is no /dev/net/tun and no CAP_NET_ADMIN here, so tailscaled runs with
# --tun=userspace-networking: no interface, no routes, no kernel module. The
# only usable transport is "tailscale nc", which pipes one TCP stream through
# the tailnet over stdio. That is why there is no socat and why the forwarder
# is a ~40 line Python duplex pump.
#
# The phone runs its own adb server on loopback (Termux adb 37.0.1) and Pocket
# Assistant's app relay in front of it on the phone's tailnet IP:
#   pocket-phone = 100.84.241.53, relay on tcp:5038
# This script dials that relay and re-exposes it on 127.0.0.1:15037, because
# 5037 is already taken by the sandbox's own adb server. adb then talks to the
# phone's device list through that port.
#
# Security: the phone node is untagged, this node is tag:la-sandbox, and the
# tailnet ACL allows only tcp:5038 between them. The relay listens on the
# tailnet IP only: never -a, never 0.0.0.0, on either side. The phone node's key
# expiry is disabled by hand in the tailnet admin console so the relay keeps
# working unattended.
#
# Anything running in this container can reach 127.0.0.1:15037 and therefore
# drive the phone: the container, not this forwarder, is the trust boundary.
#
# State lives in TS_DIR (default /workspace/.tailscale, outside the repo, no
# systemd unit); it holds the node key, so keep it private and off any shared
# or snapshotted volume:
#   tailscale_1.106.5_amd64/  extracted binaries
#   state/                    tailscaled state (login persists across runs)
#   tailscaled.sock           tailscaled control socket
#   tailscaled.log            daemon log
#
# usage: tool/remote_adb_la.sh --install   # fetch + verify + extract (once)
#        tool/remote_adb_la.sh --check     # prerequisites, reachability, env
#        tool/remote_adb_la.sh --login     # start daemon + interactive auth
#        tool/remote_adb_la.sh --run       # supervisor + 15037 forwarder
#
# Env: PHONE_TS_HOST (required for --run/--login; must be a 100.64.0.0/10
#      tailnet IPv4, the relay binds nothing else), PHONE_PORT (default 5038,
#      the phone's relay), TS_TAGS (default tag:la-sandbox), PORT (default
#      15037, the local listen port), ADB.
set -euo pipefail
# The Tailscale node key and login URL live under TS_DIR; keep them private.
umask 077

TS_VERSION=1.106.5
TS_SHA256=260dac5f494b7cac5f15afcf52231295e225d7d4200d3cee5af8ba53bc6ccf60
TS_URL="https://pkgs.tailscale.com/stable/tailscale_${TS_VERSION}_amd64.tgz"
# TS_DIR holds the node key and login state: not on a shared/snapshotted volume.
TS_DIR=${TS_DIR:-/workspace/.tailscale}
TS_BIN="$TS_DIR/tailscale_${TS_VERSION}_amd64"
TS_STATE="$TS_DIR/state"
TS_SOCK="$TS_DIR/tailscaled.sock"
TS_LOG="$TS_DIR/tailscaled.log"
TS_PID="$TS_DIR/tailscaled.pid"

# The old MAC_TS_HOST name is deliberately not accepted: it would silently dial
# the Mac's adb server. Unset it and set PHONE_TS_HOST instead.
PHONE_TS_HOST=${PHONE_TS_HOST:-}
PHONE_PORT=${PHONE_PORT:-5038}
TS_TAGS=${TS_TAGS-tag:la-sandbox} # unset -> default; explicitly empty is an error
PORT=${PORT:-15037}
ADB=${ADB:-/workspace/toolchains/android-sdk/platform-tools/adb}

STARTED_TAILSCALED=0
FORWARDER_PID=""

log() { printf 'remote_adb_la: %s\n' "$*" >&2; }
die() { log "$*"; exit 1; }
need() {
  local c
  for c in "$@"; do
    command -v "$c" >/dev/null 2>&1 || die "missing required command: $c"
  done
}

adb_lines() {
  printf 'export ADB_SERVER_SOCKET=tcp:127.0.0.1:%s   # primary: per-process\n' "$PORT"
  printf 'export ADB_REJECT_KILL_SERVER=1                # never kill the phone server\n'
  printf '# fallback only: ADB_REJECT_KILL_SERVER=1 %s -H 127.0.0.1 -P %s devices\n' "$ADB" "$PORT"
  cat <<'EOS'
Never run `adb tcpip 5555` or `adb usb` through this tunnel. Either one moves
adbd off the phone's relay onto another interface, outside the tcp:5038 ACL:
another tailnet client could then reach that adbd, and this forwarder goes
blind. If the phone must leave the relay, undo it and re-plan instead.
The phone's adb server may be 37.0.1 while this sandbox's adb client is 37.0.3.
Both report protocol 1.0.41, so a version kill is unlikely. Keep
ADB_REJECT_KILL_SERVER=1 as defense in depth: if a mismatch ever moves adb to
kill and restart the server it talks to, the kill fails with an error instead
of taking the phone's server down, and nothing on the phone restarts it. That
is also why a bare `adb kill-server` must never be aimed at the remote.
Use the numeric 127.0.0.1, never "localhost": adb treats localhost as the
local machine, and with ADB_SERVER_SOCKET=tcp:localhost:<port> it can silently
start/route to an empty local server instead of this forwarder.
Avoid a bare `adb -P 15037 ...` without -H: it defaults the host to localhost,
starts its own adb server on that port, steals it from the forwarder, and the
supervisor then restarts forever against a port it no longer owns.
EOS
}

# --- install ---------------------------------------------------------------

fetch() { # url out
  curl -fsSL --proto '=https' --max-time 60 --retry 2 -o "$2" "$1"
}

install_tailscale() {
  need curl tar sha256sum
  mkdir -p "$TS_DIR"
  chmod 700 "$TS_DIR"
  if [ -x "$TS_BIN/tailscale" ] && [ -x "$TS_BIN/tailscaled" ]; then
    log "already installed: $("$TS_BIN/tailscale" version | head -1)"
    return 0
  fi

  local tgz="$TS_DIR/tailscale_${TS_VERSION}_amd64.tgz" published
  drop_parts() { rm -f "$tgz" "$tgz.part" "$tgz.sha256.part"; }

  log "downloading $TS_URL"
  if ! fetch "$TS_URL" "$tgz.part" ||
    ! fetch "$TS_URL.sha256" "$tgz.sha256.part"; then
    drop_parts
    die "download failed (no partial files kept): $TS_URL"
  fi

  # Pinned and published hashes must agree: the published file alone proves
  # only that the server is self-consistent.
  published=$(awk '{print $1; exit}' "$tgz.sha256.part")
  [ "$published" = "$TS_SHA256" ] || {
    drop_parts
    die "published checksum $published != pinned $TS_SHA256"
  }
  printf '%s  %s\n' "$TS_SHA256" "$tgz.part" | sha256sum -c - >/dev/null || {
    drop_parts
    die "tarball checksum mismatch"
  }
  log "checksum ok"

  mv "$tgz.part" "$tgz"
  tar -xzf "$tgz" -C "$TS_DIR" || {
    drop_parts
    die "extract failed"
  }
  rm -f "$tgz" "$tgz.sha256.part"
  [ -x "$TS_BIN/tailscale" ] && [ -x "$TS_BIN/tailscaled" ] ||
    die "unexpected tarball layout under $TS_BIN"
  log "installed $("$TS_BIN/tailscale" version | head -1) in $TS_BIN"
}

# --- daemon ----------------------------------------------------------------

tailscaled_pid() { # echo the pid only if it is a live tailscaled
  local pid comm
  [ -f "$TS_PID" ] || return 1
  pid=$(cat "$TS_PID" 2>/dev/null) || return 1
  kill -0 "$pid" 2>/dev/null || return 1
  comm=$(cat "/proc/$pid/comm" 2>/dev/null || ps -o comm= -p "$pid" 2>/dev/null)
  case "$comm" in
  tailscaled*) echo "$pid" ;;
  *) return 1 ;;
  esac
}

tailscaled_up() { [ -S "$TS_SOCK" ] && tailscaled_pid >/dev/null; }

start_tailscaled() {
  tailscaled_up && return 0
  [ -x "$TS_BIN/tailscaled" ] || die "tailscale not installed; run --install"
  mkdir -p "$TS_STATE"
  chmod 700 "$TS_STATE"
  rm -f "$TS_SOCK"
  nohup "$TS_BIN/tailscaled" \
    --tun=userspace-networking \
    --statedir="$TS_STATE" \
    --socket="$TS_SOCK" \
    >>"$TS_LOG" 2>&1 &
  echo $! >"$TS_PID"
  STARTED_TAILSCALED=1
  local i
  for i in $(seq 1 50); do
    tailscaled_up && return 0
    sleep 0.2
  done
  die "tailscaled did not come up; see $TS_LOG"
}

ts() { "$TS_BIN/tailscale" --socket="$TS_SOCK" "$@"; }

logged_in() {
  ts status --json 2>/dev/null | python3 -c '
import json, sys
sys.exit(0 if json.load(sys.stdin).get("BackendState") == "Running" else 1)
' 2>/dev/null
}

cleanup() {
  if [ -n "$FORWARDER_PID" ]; then
    kill "$FORWARDER_PID" 2>/dev/null || true
    wait "$FORWARDER_PID" 2>/dev/null || true
    FORWARDER_PID=""
  fi
  if [ "$STARTED_TAILSCALED" = 1 ]; then
    if pid=$(tailscaled_pid); then kill "$pid" 2>/dev/null || true; fi
    rm -f "$TS_PID"
  fi
}

# --- validation ------------------------------------------------------------

# The relay binds a tailnet address only, so anything outside 100.64.0.0/10
# cannot be the phone and must not be dialled.
check_phone_host() {
  local a b c d octet
  [ -n "$PHONE_TS_HOST" ] ||
    {
      log "PHONE_TS_HOST is required (the phone's tailnet IPv4, e.g. 100.84.241.53)"
      return 1
    }
  [[ $PHONE_TS_HOST =~ ^[0-9]{1,3}(\.[0-9]{1,3}){3}$ ]] ||
    {
      log "PHONE_TS_HOST must be an IPv4 literal (e.g. 100.84.241.53), got '$PHONE_TS_HOST'"
      return 1
    }
  IFS=. read -r a b c d <<<"$PHONE_TS_HOST"
  for octet in "$a" "$b" "$c" "$d"; do
    [ "$octet" -le 255 ] || {
      log "PHONE_TS_HOST '$PHONE_TS_HOST' has an octet above 255"
      return 1
    }
  done
  if [ "$a" != 100 ] || [ "$b" -lt 64 ] || [ "$b" -gt 127 ]; then
    log "PHONE_TS_HOST '$PHONE_TS_HOST' is not in 100.64.0.0/10; the relay only binds tailnet addresses"
    return 1
  fi
}

# --- check -----------------------------------------------------------------

status_summary() { # "BackendState|tag,tag" or nothing when the daemon is down
  ts status --json 2>/dev/null | python3 -c '
import json, sys
try:
    d = json.load(sys.stdin)
except Exception:
    raise SystemExit
tags = (d.get("Self") or {}).get("Tags") or []
print("%s|%s" % (d.get("BackendState", "unknown"), ",".join(tags) or "none"))
' 2>/dev/null
}

# tailscale nc takes no timeout flag, and a dropped packet means no tailnet path
# to the relay, so timeout(1) is the only bound. One attempt, never fatal:
# --check must stay useful before the relay exists.
probe_phone() {
  local err rc
  err=$(timeout 10 "$TS_BIN/tailscale" --socket="$TS_SOCK" nc "$PHONE_TS_HOST" "$PHONE_PORT" </dev/null 2>&1 >/dev/null) && rc=0 || rc=$?
  case $rc in
  0) log "ok      phone relay ${PHONE_TS_HOST}:${PHONE_PORT} reachable" ;;
  124) log "WARN    phone relay ${PHONE_TS_HOST}:${PHONE_PORT} timed out after 10s (relay off, ACL drop, or node asleep)" ;;
  *) log "WARN    phone relay ${PHONE_TS_HOST}:${PHONE_PORT} unreachable: ${err%%$'\n'*}" ;;
  esac
}

# This node must not publish anything: serve or funnel would expose the
# container to the tailnet or the internet.
exposed_services() {
  local sub out
  for sub in serve funnel; do
    if out=$(ts "$sub" status 2>/dev/null); then
      out=$(printf '%s\n' "$out" | grep -vE '^No (serve|funnel) config' || true)
      if [ -n "$out" ]; then
        log "WARN    tailscale $sub publishes from this node:"
        printf '%s\n' "$out" | sed 's/^/  /' >&2
      else
        log "ok      tailscale $sub: nothing published"
      fi
    else
      log "n/a     tailscale $sub status unsupported by this build"
    fi
  done
}

check() {
  local rc=0 c summary host_ok=0 daemon_up=0
  for c in python3 tar curl; do
    if command -v "$c" >/dev/null 2>&1; then
      log "ok      $c"
    else
      log "MISSING $c"
      rc=1
    fi
  done
  if [ -x "$ADB" ]; then
    log "adb     $ADB"
  else
    log "MISSING adb at $ADB (set ADB=... to override)"
    rc=1
  fi

  if curl -fsSI --proto '=https' --max-time 15 "$TS_URL" >/dev/null 2>&1; then
    log "ok      pkgs.tailscale.com reachable"
  else
    log "FAILED  pkgs.tailscale.com unreachable (HTTPS to $TS_URL)"
    rc=1
  fi

  if [ -x "$TS_BIN/tailscale" ]; then
    log "ok      $("$TS_BIN/tailscale" version | head -1)"
  else
    log "absent  tailscale ${TS_VERSION} (run --install)"
  fi

  if [ -n "$PHONE_TS_HOST" ] && ! check_phone_host; then
    rc=1
  elif [ -n "$PHONE_TS_HOST" ]; then
    host_ok=1
  fi

  if tailscaled_up; then
    log "ok      tailscaled running (pid $(tailscaled_pid))"
    daemon_up=1
    summary=$(status_summary || true)
    if [ -n "$summary" ]; then
      log "backend ${summary%%|*}; tags ${summary#*|}"
    fi
    exposed_services
  elif [ -S "$TS_SOCK" ]; then
    log "stale   $TS_SOCK without a live pid (run --login)"
  else
    log "absent  tailscaled not started (run --login)"
  fi

  if [ "$daemon_up" = 1 ] && [ "$host_ok" = 1 ]; then
    probe_phone
  else
    log "n/a     phone relay probe (needs PHONE_TS_HOST in 100.64.0.0/10 and a running tailscaled)"
  fi

  printf '\nPHONE_TS_HOST: %s\n' "${PHONE_TS_HOST:-<unset — export the phone tailnet IP, e.g. 100.84.241.53>}"
  printf 'PHONE_PORT   : %s\n' "$PHONE_PORT"
  printf 'TS_TAGS      : %s\n' "${TS_TAGS:-<none>}"
  printf 'PORT         : %s\n' "$PORT"
  adb_lines
  printf '\n'
  if [ -x "$ADB" ]; then
    log "sandbox adb: $("$ADB" version 2>&1 | tr '\n' ' ')"
  fi
  return $rc
}

# --- login -----------------------------------------------------------------

login() {
  need python3
  [ -n "$TS_TAGS" ] || die "TS_TAGS is empty; an untagged node would be denied by ACLs (e.g. TS_TAGS=tag:la-sandbox)"
  start_tailscaled
  mkdir -p "$TS_DIR"
  : >"$TS_DIR/login.log"
  chmod 600 "$TS_DIR/login.log" # it will hold the login URL, which is a credential

  # up blocks until the user finishes the browser dance; run it in the
  # background so the URL can be printed as soon as it appears.
  ts up --hostname=la-sandbox --accept-dns=false \
    --advertise-tags="$TS_TAGS" >"$TS_DIR/login.log" 2>&1 &
  local up_pid=$! url="" rc=0
  while kill -0 "$up_pid" 2>/dev/null; do
    if [ -z "$url" ]; then
      url=$(grep -Eo 'https://login\.tailscale\.com/[A-Za-z0-9/_-]+' "$TS_DIR/login.log" | head -1 || true)
      [ -n "$url" ] && printf '\nOpen this URL to authenticate this node:\n\n  %s\n\n' "$url"
    fi
    sleep 1
  done
  wait "$up_pid" || rc=$?
  if [ "$rc" -ne 0 ]; then
    log "tailscale up failed (rc=$rc):"
    sed 's/^/  /' "$TS_DIR/login.log" >&2
  fi
  rm -f "$TS_DIR/login.log" # the login URL is a credential: drop it even on failure

  logged_in || log "not logged in yet; rerun --login if authentication did not complete"
  printf '\n--- tailscale status ---\n'
  ts status || true
  printf '\n'
  adb_lines
}

# --- run -------------------------------------------------------------------

forward() {
  # exec: the background job must be python itself, or the trap's kill only
  # reaches the wrapper subshell and the listener survives.
  exec python3 - "$TS_BIN/tailscale" "$TS_SOCK" "$PHONE_TS_HOST" "$PHONE_PORT" "$PORT" <<'PY'
import asyncio, sys

TS, SOCK, HOST = sys.argv[1], sys.argv[2], sys.argv[3]
PHONE_PORT, PORT = int(sys.argv[4]), int(sys.argv[5])


async def pump(reader, writer):
    try:
        while True:
            chunk = await reader.read(65536)
            if not chunk:
                break
            writer.write(chunk)
            await writer.drain()
    except (BrokenPipeError, ConnectionResetError, OSError):
        pass
    finally:
        try:
            writer.close()
        except OSError:
            pass


async def handle(reader, writer):
    peer = writer.get_extra_info("peername")
    try:
        proc = await asyncio.create_subprocess_exec(
            TS, "--socket=" + SOCK, "nc", HOST, str(PHONE_PORT),
            stdin=asyncio.subprocess.PIPE,
            stdout=asyncio.subprocess.PIPE,
            stderr=asyncio.subprocess.PIPE,
        )
    except OSError as err:
        print("cannot spawn tailscale nc: %s" % err, file=sys.stderr, flush=True)
        writer.close()
        return
    print("open  %s" % (peer,), file=sys.stderr, flush=True)

    async def note_stderr():
        line = await proc.stderr.readline()
        if line:
            print("nc %s: %s" % (peer, line.decode("utf-8", "replace").rstrip()),
                  file=sys.stderr, flush=True)

    to_nc = asyncio.ensure_future(pump(reader, proc.stdin))
    from_nc = asyncio.ensure_future(pump(proc.stdout, writer))
    err = asyncio.ensure_future(note_stderr())
    done, _ = await asyncio.wait({to_nc, from_nc}, return_when=asyncio.FIRST_COMPLETED)
    if from_nc in done:
        # The remote side closed; no reply can arrive after this.
        to_nc.cancel()
    else:
        # The client half-closed after its request. adb exec-out/pull do that
        # with large payloads, so let the reply drain instead of truncating it.
        try:
            proc.stdin.close()
        except OSError:
            pass
        try:
            await asyncio.wait_for(from_nc, 30)
        except asyncio.TimeoutError:
            from_nc.cancel()
    for task in (to_nc, from_nc, err):
        if not task.done():
            task.cancel()
    await asyncio.gather(to_nc, from_nc, err, return_exceptions=True)
    try:
        proc.kill()
    except ProcessLookupError:
        pass
    await proc.wait()
    try:
        writer.close()
    except OSError:
        pass
    print("close %s" % (peer,), file=sys.stderr, flush=True)


async def main():
    server = await asyncio.start_server(handle, "127.0.0.1", PORT)
    print("forwarding 127.0.0.1:%d -> %s:%d via tailscale nc" % (PORT, HOST, PHONE_PORT),
          file=sys.stderr, flush=True)
    async with server:
        await server.serve_forever()


try:
    asyncio.run(main())
except KeyboardInterrupt:
    pass
PY
}

wait_logged_in() { # seconds; tailscaled reports Starting before Running
  local i
  for i in $(seq 1 "$1"); do
    logged_in && return 0
    sleep 1
  done
  return 1
}

wait_or_timeout() { # pid seconds; 0 while the pid is still alive
  local i
  for i in $(seq 1 "$2"); do
    kill -0 "$1" 2>/dev/null || return 1
    sleep 1
  done
  return 0
}

run() {
  local var
  for var in PORT PHONE_PORT; do
    case "${!var}" in '' | *[!0-9]*) die "$var must be numeric 1-65535, got '${!var}'" ;; esac
    [ "${!var}" -ge 1 ] && [ "${!var}" -le 65535 ] ||
      die "$var must be between 1 and 65535, got '${!var}'"
  done
  check_phone_host || exit 1
  [ -x "$TS_BIN/tailscale" ] || die "tailscale not installed; run --install"
  need python3 flock ss
  mkdir -p "$TS_DIR"
  chmod 700 "$TS_DIR"
  exec 9>"$TS_DIR/run.lock"
  flock -n 9 || die "another --run holds $TS_DIR/run.lock"
  trap cleanup EXIT
  trap 'exit 130' INT TERM

  printf '\n'
  adb_lines
  printf '\n'

  local rc
  while :; do
    start_tailscaled
    wait_logged_in 10 ||
      die "tailscaled is not logged in (BackendState != Running); run --login"
    if ss -ltn "sport = :$PORT" 2>/dev/null | grep -q LISTEN; then
      die "port $PORT already listening locally; free it (local `adb kill-server` only), or set PORT"
    fi
    forward &
    FORWARDER_PID=$!
    while wait_or_timeout "$FORWARDER_PID" 30; do
      if ! logged_in; then
        log "tailnet login lost while forwarding; stopping"
        die "not logged in any more; run --login, then --run again"
      fi
    done
    rc=0
    wait "$FORWARDER_PID" || rc=$?
    FORWARDER_PID=""
    log "forwarder exited (rc=$rc); restarting in 2s"
    sleep 2
  done
}

# --- main ------------------------------------------------------------------

case "${1:-}" in
--install) install_tailscale ;;
--check) check ;;
--login) login ;;
--run) run ;;
*) awk 'NR==1{next} /^set -euo/{exit} {sub(/^# ?/,""); print}' "$0"; exit 2 ;;
esac
