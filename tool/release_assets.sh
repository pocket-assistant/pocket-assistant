#!/usr/bin/env bash
# Produces the two files the in-app updater reads from a published release:
# dist/pocket-assistant.apk and dist/version.json.
#
# usage: tool/release_assets.sh <app-release.apk> <versionName> <versionCode>
set -euo pipefail

apk=${1:?usage: tool/release_assets.sh <apk> <versionName> <versionCode>}
name=${2:?versionName is required}
code=${3:?versionCode is required}

out=dist
mkdir -p "$out"
cp "$apk" "$out/pocket-assistant.apk"
size=$(stat -c %s "$out/pocket-assistant.apk")
sha=$(sha256sum "$out/pocket-assistant.apk" | cut -d' ' -f1)
printf '{"versionCode":%s,"versionName":"%s","sha256":"%s","size":%s}\n' \
  "$code" "$name" "$sha" "$size" > "$out/version.json"
cat "$out/version.json"
