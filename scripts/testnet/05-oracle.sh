#!/usr/bin/env bash
# Deploys the oracle and records it in the deployment file.
#
#   stage   05-oracle.sh <release tag>: the binary attached to that release,
#           deployed twice: the feed, and a separate contract for the checks
#   dev     05-oracle.sh: the local build, deployed once, for the checks
source "$(dirname "$0")/oracle-lib.sh"

wasm_name=reference_value_oracle.wasm
if [[ "$ENVIRONMENT" == stage ]]; then
  tag=${1:-}
  [[ "$tag" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]] || die "usage: 05-oracle.sh <release tag>, for example v0.1.0"
  # Never a local build: only the release binary has an attestation, and a
  # build on another machine can give another hash.
  mkdir -p "$STATE_DIR/releases/$tag"
  wasm="$STATE_DIR/releases/$tag/$wasm_name"
  curl -fsSLo "$wasm" "https://github.com/trakx/stellar-strategy-rails/releases/download/$tag/$wasm_name"
  attestation=$(stellar contract info build --wasm "$wasm" 2>&1) || die "no attestation for $tag: $attestation"
  grep -qE "refs/tags/$tag\$" <<< "$attestation" || die "the attestation is not for $tag: $attestation"
  contracts=(feed checks)
else
  wasm="$ROOT/artifacts/$wasm_name"
  [[ -f "$wasm" ]] || die "no build at $wasm, run make build first"
  contracts=(checks)
fi
wasm_hash=$(sha256sum "$wasm" | cut -d' ' -f1)
[[ "$ENVIRONMENT" == stage ]] || tag="local-${wasm_hash:0:8}"

admin=$(address oracle-admin)
co_admin=$(address oracle-co-admin)
publisher=$(address oracle-publisher)
feed=$(oracle_feed)
config=$(oracle_config)

if [[ ! -f "$ORACLE_DEPLOYMENT" ]]; then
  jq -n --arg environment "$ENVIRONMENT" --argjson run "$RUN" \
    --arg admin "$admin" --arg co_admin "$co_admin" --arg publisher "$publisher" \
    --argjson feed "$feed" --argjson config "$config" \
    '{network: "testnet", environment: $environment, run: $run,
      roles: {admin: $admin, coAdmin: $co_admin, publisher: $publisher},
      feed: $feed, config: $config, deployments: []}' > "$ORACLE_DEPLOYMENT"
fi

# --optimize=false: the binary goes to the network byte for byte.
stellar contract upload --quiet --wasm "$wasm" --optimize=false --source-account "$(key oracle-admin)" \
  --inclusion-fee 10000 > /dev/null

for contract in "${contracts[@]}"; do
  if jq -e --arg contract "$contract" --arg tag "$tag" \
    '.deployments[] | select(.contract == $contract and .tag == $tag)' "$ORACLE_DEPLOYMENT" > /dev/null; then
    info "$contract $tag already deployed"
    continue
  fi
  label="deploy oracle $contract $tag"
  # The address depends only on the deployer and this salt, so running the
  # script again finds the contract instead of creating another one.
  salt=$(printf %s "$contract $tag" | sha256sum | cut -d' ' -f1)
  id=$(stellar contract id wasm --salt "$salt" --source-account "$admin")
  if ! recorded "$label"; then
    tx=$(stellar contract deploy --quiet --wasm "$wasm" --optimize=false --salt "$salt" --source-account "$admin" \
      --inclusion-fee 10000 --build-only -- --admin "$admin" --co_admin "$co_admin" --publisher "$publisher" \
      --feed "$feed" --config "$config")
    submit "$label" "$(stellar tx simulate --quiet --source-account "$admin" "$tx")" oracle-admin
  fi
  updated=$(jq --arg contract "$contract" --arg tag "$tag" --arg hash "$wasm_hash" --arg id "$id" \
    --arg transaction "$(recorded_hash "$label")" \
    --arg date "$(awk -F '\t' -v label="$label" '$2 == label { print substr($1, 1, 10) }' "$LOG")" \
    '.deployments += [{contract: $contract, tag: $tag, wasmHash: $hash, address: $id,
      transaction: $transaction, date: $date}]' "$ORACLE_DEPLOYMENT")
  echo "$updated" > "$ORACLE_DEPLOYMENT"
  info "$contract deployed: $id"
done

"$ROOT/scripts/testnet/verify-oracle.sh"
