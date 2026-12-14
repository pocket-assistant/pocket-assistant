#!/usr/bin/env bash
# Concatenates the GitHub Pages chapters into the handbook shipped in the APK.
# usage: tool/build_agent_docs.sh
set -euo pipefail

root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
out="$root/assets/agent_docs.md"

{
  printf '# Pocket Assistant handbook\n\n'
  printf 'This is the bundled copy of https://pocket-assistant.github.io/pocket-assistant/.\n'
  printf 'Use the read_docs tool to read a section by topic, or pass all.\n'
  for name in README agent harness home proactive improvement connectors releases development troubleshooting; do
    printf '\n---\n\n'
    cat "$root/site/$name.md"
  done
} > "$out"

wc -l "$out"
