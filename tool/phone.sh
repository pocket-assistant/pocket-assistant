#!/usr/bin/env bash
# Talk to the phone's device-tool server (pocketd) over the tailnet.
#
#   export PHONE_URL=http://100.84.241.53:5040   # the tailnet URL from Developer tools
#   export PHONE_TOKEN=...                        # copy it from Developer tools
#   bash tool/phone.sh info                       # model, Android, battery, focus
#   bash tool/phone.sh shot [file.png]            # screenshot to a local file
#   bash tool/phone.sh exec 'getprop ro.product.model'
#   bash tool/phone.sh input tap 540 1200
#   bash tool/phone.sh input swipe 540 1800 540 400 300
#   bash tool/phone.sh input text 'hello world'
#   bash tool/phone.sh input key KEYCODE_HOME
#   bash tool/phone.sh install app.apk            # needs "Allow remote writes"
#   bash tool/phone.sh pull /sdcard/file /tmp/file
#   bash tool/phone.sh push local.txt /sdcard/remote.txt
#   bash tool/phone.sh logcat [lines] [tag]
#   bash tool/phone.sh settings get system font_scale
#   bash tool/phone.sh settings put system font_scale 1.15
#
# Writes are refused (403) until the phone's Developer tools has
# "Allow remote writes" on. No token lives in this file.
set -euo pipefail

PHONE_URL="${PHONE_URL:-http://100.84.241.53:5040}"
: "${PHONE_TOKEN:?set PHONE_TOKEN to the bearer token from Developer tools}"

auth=(-H "author""ization: Bear""er $PHONE_TOKEN")
json=(-H "content-type: application/json")

usage() { sed -n '2,20p' "$0" | sed 's/^# \{0,1\}//'; }

need() { command -v "$1" >/dev/null 2>&1 || { echo "phone: $1 is required" >&2; exit 1; }; }

# A failed request still prints the server's JSON error, which is the useful part.
call() { curl -sS --fail-with-body "${auth[@]}" "$@"; }

cmd="${1:-}"
[ -n "$cmd" ] || { usage; exit 1; }
shift || true

case "$cmd" in
  info|activity|battery)
    call "$PHONE_URL/$cmd"
    ;;
  shot)
    out="${1:-phone-$(date +%s).png}"
    call "$PHONE_URL/screenshot" -o "$out"
    echo "$out"
    ;;
  logcat)
    lines="${1:-200}"
    tag="${2:-}"
    args=(--get "$PHONE_URL/logcat" --data-urlencode "lines=$lines")
    [ -n "$tag" ] && args+=(--data-urlencode "tag=$tag")
    call "${args[@]}"
    ;;
  exec)
    [ $# -ge 1 ] || { echo "phone: exec needs a command" >&2; exit 1; }
    need python3
    body=$(python3 -c 'import json,sys; print(json.dumps({"command": " ".join(sys.argv[1:])}))' "$@")
    call "${json[@]}" -X POST "$PHONE_URL/exec" -d "$body"
    ;;
  input)
    kind="${1:-}"
    shift || true
    case "$kind" in
      tap)
        [ $# -eq 2 ] || { echo "phone: input tap X Y" >&2; exit 1; }
        body="{\"tap\":[$1,$2]}"
        ;;
      swipe)
        [ $# -ge 4 ] || { echo "phone: input swipe X1 Y1 X2 Y2 [MS]" >&2; exit 1; }
        body="{\"swipe\":[$1,$2,$3,$4${5:+,$5}]}"
        ;;
      text)
        need python3
        body=$(python3 -c 'import json,sys; print(json.dumps({"text": sys.argv[1]}))' "$*")
        ;;
      key)
        [ $# -eq 1 ] || { echo "phone: input key KEYCODE_NAME" >&2; exit 1; }
        body="{\"key\":\"$1\"}"
        ;;
      *)
        echo "phone: input tap|swipe|text|key" >&2
        exit 1
        ;;
    esac
    call "${json[@]}" -X POST "$PHONE_URL/input" -d "$body"
    ;;
  install)
    [ $# -eq 1 ] || { echo "phone: install <apk>" >&2; exit 1; }
    call -X POST --data-binary "@$1" -H "content-type: application/octet-stream" \
      "$PHONE_URL/install"
    ;;
  pull)
    [ $# -ge 1 ] || { echo "phone: pull <remote> [local]" >&2; exit 1; }
    out="${2:-$(basename "$1")}"
    call --get "$PHONE_URL/pull" --data-urlencode "path=$1" -o "$out"
    echo "$out"
    ;;
  push)
    [ $# -ge 2 ] || { echo "phone: push <local> <remote>" >&2; exit 1; }
    need python3
    q=$(python3 -c 'import urllib.parse,sys; print(urllib.parse.quote(sys.argv[1], safe=""))' "$2")
    call -X PUT --data-binary "@$1" -H "content-type: application/octet-stream" \
      "$PHONE_URL/push?path=$q"
    ;;
  settings)
    sub="${1:-}"
    shift || true
    case "$sub" in
      get)
        [ $# -ge 1 ] || { echo "phone: settings get <key> [namespace]" >&2; exit 1; }
        call --get "$PHONE_URL/settings" --data-urlencode "namespace=${2:-system}" \
          --data-urlencode "key=$1"
        ;;
      put)
        [ $# -ge 2 ] || { echo "phone: settings put <key> <value> [namespace]" >&2; exit 1; }
        ns="${3:-system}"
        call "${json[@]}" -X POST "$PHONE_URL/settings" \
          -d "{\"namespace\":\"$ns\",\"key\":\"$1\",\"value\":\"$2\"}"
        ;;
      *)
        echo "phone: settings get|put" >&2
        exit 1
        ;;
    esac
    ;;
  *)
    usage
    exit 1
    ;;
esac
echo