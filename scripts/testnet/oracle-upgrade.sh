#!/usr/bin/env bash
# Upgrades the dev oracle for real: announces the new code, then applies it when
# the delay has passed. Run it once to announce and again 24 hours later. The
# new code is the same source with another build label (make build-upgrade), so
# only the hash differs. The second run applies what was announced, not a new
# build.
#
#   oracle-upgrade.sh [contract]   by default, the latest deployment
source "$(dirname "$0")/oracle-lib.sh"
[[ "$ENVIRONMENT" == dev ]] || die "the upgrade test runs on dev only"

oracle=${1:-$(oracle_address checks)}
label() { echo "$1 (${oracle:0:8})"; }
live_hash() { stellar contract info hash --quiet --id "$oracle"; }

# govern <step> <function> [arguments]: signed by both governance keys.
govern() {
  local step=$1 tx
  shift
  tx=$(prepare "$oracle" oracle-admin "$@")
  submit "$(label "$step")" "$(authorize "$tx" oracle-co-admin)" oracle-admin
}

if recorded "$(label "apply upgrade")"; then
  echo "already upgraded: $oracle runs $(live_hash)"
  exit 0
fi

if ! recorded "$(label "schedule upgrade")"; then
  wasm="$ROOT/artifacts/upgrade/reference_value_oracle.wasm"
  [[ -f "$wasm" ]] || die "no build at $wasm, run make build-upgrade first"
  stellar contract upload --quiet --wasm "$wasm" --optimize=false --source-account "$(key oracle-admin)" \
    --inclusion-fee 10000 > /dev/null
  govern "schedule upgrade" schedule_upgrade --wasm_hash "$(sha256sum "$wasm" | cut -d' ' -f1)"
fi

pending=$(read_oracle "$oracle" pending_upgrade)
new_hash=$(jq -r .wasm_hash <<< "$pending")
available_at=$(jq -r .available_at <<< "$pending")
if (($(date +%s) < available_at + 10)); then
  echo "announced: $new_hash can be applied after $(date -u -d "@$available_at" +%FT%TZ)"
  exit 0
fi

state() { echo "$(read_oracle "$oracle" latest_reference_value) $(read_oracle "$oracle" config)"; }
before=$(state)
old_hash=$(live_hash)
govern "apply upgrade" apply_upgrade
[[ $(live_hash) == "$new_hash" ]] || die "the contract still runs $(live_hash)"
[[ $(state) == "$before" ]] || die "the upgrade changed the stored value or the settings"
echo "upgraded from $old_hash to $new_hash, value and settings kept"
