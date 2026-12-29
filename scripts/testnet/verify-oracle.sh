#!/usr/bin/env bash
# Reads the oracle contracts and compares them with the deployment file. Needs
# no key and sends no transaction.
source "$(dirname "$0")/oracle-lib.sh"

[[ -f "$ORACLE_DEPLOYMENT" ]] || die "no deployment file at $ORACLE_DEPLOYMENT"
check() {
  local label=$1 expected=$2 actual=$3
  [[ "$expected" == "$actual" ]] || die "$label: expected $expected, got $actual"
  echo "ok  $label: $actual"
}
# The CLI prints 64-bit numbers as text, so both sides are compared as text.
canonical() { jq -Sc 'walk(if type == "number" then tostring else . end)'; }

while read -r deployment; do
  field() { jq -r ".$1" <<< "$deployment"; }
  id=$(field address)
  name="$(field contract) $(field tag)"
  echo "$name: $id"
  check "$name WASM hash" "$(field wasmHash)" "$(stellar contract info hash --quiet --id "$id")"
  for role in admin:admin co_admin:coAdmin publisher:publisher; do
    check "$name ${role%:*}" "$(jq -r ".roles.${role#*:}" "$ORACLE_DEPLOYMENT")" "$(read_oracle "$id" "${role%:*}" | jq -r .)"
  done
  check "$name feed" "$(jq .feed "$ORACLE_DEPLOYMENT" | canonical)" "$(read_oracle "$id" feed | canonical)"
  check "$name settings" "$(jq .config "$ORACLE_DEPLOYMENT" | canonical)" "$(read_oracle "$id" config | canonical)"
  if [[ "$ENVIRONMENT" == stage ]]; then
    attestation=$(stellar contract info build --id "$id" 2>&1) || die "no attestation: $attestation"
    grep -qE "refs/tags/$(field tag)\$" <<< "$attestation" || die "the attestation is not for $(field tag): $attestation"
    echo "ok  $name attestation: refs/tags/$(field tag)"
  fi
done < <(jq -c '.deployments[]' "$ORACLE_DEPLOYMENT")
