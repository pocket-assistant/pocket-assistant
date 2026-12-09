#!/usr/bin/env bash
# Drives one real turn on a connected device and captures the evidence.
#
#   ./tool/verify_agent_turn.sh [apk]
#
# Writes to out/verify-<timestamp>/: a screenshot per step, the app's logcat, and
# a summary that names what failed. Screenshots are the point: a turn that returns
# nothing looks identical to a turn that never started unless you look.
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APK="${1:-$ROOT/build/app/outputs/flutter-apk/app-release.apk}"
ADB="${ADB:-$HOME/Library/Android/sdk/platform-tools/adb}"
PKG="app.pocketassistant"
STAMP="$(date +%Y%m%d-%H%M%S)"
OUT="$ROOT/out/verify-$STAMP"
mkdir -p "$OUT"

say() { printf "==> %s\n" "$1" | tee -a "$OUT/summary.txt"; }
fail() { printf "FAIL: %s\n" "$1" | tee -a "$OUT/summary.txt"; exit 1; }

DEVICE="$("$ADB" devices | awk 'NR>1 && $2=="device" {print $1; exit}')"
[ -n "${DEVICE:-}" ] || fail "no authorised device (adb devices)"
say "device $DEVICE"

[ -f "$APK" ] || fail "no APK at $APK"
say "installing $(basename "$APK")"
"$ADB" install -r "$APK" >>"$OUT/install.log" 2>&1 || fail "install failed, see install.log"

say "launching"
"$ADB" shell am force-stop "$PKG"
"$ADB" shell am start -n "$PKG/.MainActivity" >/dev/null
sleep 6
"$ADB" exec-out screencap -p > "$OUT/01-home.png"

# Chat tab: the bar is the only navigation, so its bounds are stable enough to find
say "checking the runtime"
"$ADB" shell input tap 108 199     # hamburger -> settings
sleep 3
"$ADB" shell uiautomator dump /sdcard/verify.xml >/dev/null 2>&1
STATE="$("$ADB" shell cat /sdcard/verify.xml | tr ">" "\n" | grep -o 'Runtime&#10;[a-z ]*' | head -1)"
say "runtime row says: ${STATE:-unknown}"
case "$STATE" in
  *installed*)
    say "runtime already installed" ;;
  *)
    say "installing the runtime (30 MB copy, 3,415 files; about 40 s)"
    "$ADB" shell input tap 540 1130
    for i in $(seq 1 24); do
      sleep 10
      "$ADB" shell uiautomator dump /sdcard/verify.xml >/dev/null 2>&1
      STATE="$("$ADB" shell cat /sdcard/verify.xml | tr ">" "\n" | grep -o 'Runtime&#10;[a-z ]*' | head -1)"
      case "$STATE" in
        *installed*) say "runtime installed"; break ;;
      esac
      if [ "$i" = "24" ]; then
        "$ADB" exec-out screencap -p > "$OUT/00-runtime-failed.png"
        fail "the runtime never reached installed"
      fi
    done ;;
esac
"$ADB" shell input tap 75 155      # back to the tabs
sleep 2

say "opening Chat"
"$ADB" shell input tap 540 2185
sleep 2
"$ADB" exec-out screencap -p > "$OUT/02-chat.png"

# The composer sits above the bar; tapping it raises the keyboard and moves it up
say "typing a prompt"
"$ADB" shell input tap 400 1975
sleep 2
"$ADB" shell input text "say%sone%sshort%ssentence%sabout%swhere%syou%srun"
sleep 1
"$ADB" exec-out screencap -p > "$OUT/03-typed.png"
"$ADB" shell input tap 954 1137
sleep 2
"$ADB" exec-out screencap -p > "$OUT/04-working.png"

say "waiting for the turn to settle"
for i in $(seq 1 30); do sleep 5; done
"$ADB" exec-out screencap -p > "$OUT/05-settled.png"

PID="$("$ADB" shell pidof "$PKG" | tr -d "\r")"
if [ -n "${PID:-}" ]; then
  "$ADB" logcat -d --pid="$PID" > "$OUT/logcat.txt" 2>/dev/null || true
fi

say "evidence in $OUT"
say "check 04 (status line visible) and 05 (an answer, not a spinner)"

# A runtime that installed but never started Pi shows up here, not on screen.
if grep -qiE "pi could not start|proxy_error|runtime is incomplete" "$OUT/logcat.txt" 2>/dev/null; then
  fail "the log names a runtime or proxy failure, see $OUT/logcat.txt"
fi
say "no runtime or proxy failures in the log"
