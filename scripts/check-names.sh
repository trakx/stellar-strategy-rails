#!/usr/bin/env bash
# Fails when "nav" is a word in a public name of a contract: its crate, or any
# function, parameter, type, field, event or error in the interface.
# See docs/NAMING.md.
#
#   check-names.sh <wasm>...
set -euo pipefail
(($# > 0)) || { echo "usage: check-names.sh <wasm>..." >&2; exit 2; }

for wasm in "$@"; do
  interface=$(stellar contract info interface --quiet --wasm "$wasm" --output json)
  names=$(basename "$wasm" .wasm; jq -r 'walk(if type == "object" then del(.doc) else . end) | .. | strings' <<< "$interface")
  if found=$(grep -E '(^|[^a-z])nav([^a-z]|$)|Nav([^a-z]|$)|(^|[^A-Z])NAV([^A-Z]|$)|NAV[A-Z][a-z]' <<< "$names"); then
    echo "error: $wasm uses \"nav\" in public names:" >&2
    sort -u <<< "$found" >&2
    exit 1
  fi
  echo "ok  $wasm: $(sort -u <<< "$names" | wc -l | tr -d ' ') names checked"
done
