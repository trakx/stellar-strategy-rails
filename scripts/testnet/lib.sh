# shellcheck shell=bash disable=SC2034 # the scripts that source this file use the variables
# Shared settings and helpers for the testnet scripts. Sourced, never executed.

set -euo pipefail

die() { echo "error: $*" >&2; exit 1; }
info() { echo "-- $*" >&2; }

ENVIRONMENT=${ENVIRONMENT:-dev}
RUN=${RUN:-1}
case "$ENVIRONMENT" in
  dev) HOME_DOMAIN="" ;;
  stage) HOME_DOMAIN="stage-stellar.trakx.io" ;;
  *) die "ENVIRONMENT must be dev or stage, got '$ENVIRONMENT'" ;;
esac
[[ "$RUN" =~ ^[1-9][0-9]*$ ]] || die "RUN must be a positive integer, got '$RUN'"

# The network is fixed on purpose: a signature made with this passphrase is
# invalid on any other network, mainnet included.
unset STELLAR_NETWORK
export STELLAR_RPC_URL="https://soroban-testnet.stellar.org"
export STELLAR_NETWORK_PASSPHRASE="Test SDF Network ; September 2015"

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
STATE_DIR="$ROOT/.stellar"
export XDG_CONFIG_HOME="$STATE_DIR" XDG_DATA_HOME="$STATE_DIR"
mkdir -p "$STATE_DIR/stellar" "$STATE_DIR/log"
if [[ ! -f "$STATE_DIR/stellar/config.toml" ]]; then
  # Stops the CLI from loading .env files found in parent directories.
  printf '[settings]\ndotenv_parent_resolution = false\n' > "$STATE_DIR/stellar/config.toml"
fi

# The CLI warns on every call when the working directory contains .stellar.
cd /

LOG="$STATE_DIR/log/$ENVIRONMENT-$RUN.tsv"
touch "$LOG"

# Only stage is published: its addresses are the public evidence.
if [[ "$ENVIRONMENT" == stage ]]; then
  DEPLOYMENT="$ROOT/deployments/testnet-stage.json"
  ORACLE_DEPLOYMENT="$ROOT/deployments/testnet-stage-oracle.json"
else
  DEPLOYMENT="$STATE_DIR/testnet-$ENVIRONMENT-$RUN.json"
  ORACLE_DEPLOYMENT="$STATE_DIR/testnet-$ENVIRONMENT-$RUN-oracle.json"
fi

ASSET_CODE=EDOT
UNIT=10000000 # 1 EDOT, 7 decimals
DISTRIBUTION_CAP=$((10000 * UNIT))
FIRST_ISSUANCE=$((1000 * UNIT))
INVESTOR_PAYMENT=$((100 * UNIT))

# Signers of the issuer. Every weight except compliance is even and so are the
# medium and high thresholds, so the compliance key never completes a set of
# signers that is one short. signer-rules.sh checks all of them.
OPERATIONAL_WEIGHT=6
COLD_WEIGHT=10
COMPLIANCE_WEIGHT=1
ISSUER_LOW=1
ISSUER_MEDIUM=12
ISSUER_HIGH=20

# Thresholds as the ledger stores them: master weight, low, medium, high.
ISSUER_THRESHOLDS=$(printf '00%02x%02x%02x' "$ISSUER_LOW" "$ISSUER_MEDIUM" "$ISSUER_HIGH")
DISTRIBUTION_THRESHOLDS=00030304 # 0, 3, 3, 4
ISSUER_FLAGS=11                  # required (1), revocable (2), clawback (8)

OPERATIONAL_KEYS=(operational-1 operational-2 operational-3)
COLD_KEYS=(cold-1 cold-2)
SIGNERS=("${OPERATIONAL_KEYS[@]}" "${COLD_KEYS[@]}" compliance payment)
ACCOUNTS=(issuer distribution investor-a investor-b investor-c)
ORACLE_ROLES=(oracle-admin oracle-co-admin oracle-publisher)
# Signs the login challenges of the compliance service (SEP-10). It has no role
# on any account and is never funded.
UNFUNDED_KEYS=(sep10)

key() { echo "$ENVIRONMENT-$RUN-$1"; }
address() { stellar keys address "$(key "$1")"; }
asset() { echo "$ASSET_CODE:$(address issuer)"; }

account() { stellar ledger entry fetch account --account "$1" | jq -c '.entries[0].val.account // empty'; }
trustline() { stellar ledger entry fetch trustline --account "$1" --asset "$2" | jq -c '.entries[0].val.trustline // empty'; }
# Account authorization is bit 1 of the trustline flags.
is_authorized() { [[ $(trustline "$1" "$2" | jq '.flags % 2') == 1 ]]; }
balance() { trustline "$1" "$2" | jq -r '.balance // "0"'; }

# The fee covers the largest transaction built here (eight operations).
new_tx() {
  local operation=$1 source=$2
  shift 2
  stellar tx new "$operation" --source-account "$source" --inclusion-fee 10000 --build-only "$@"
}

# add_operation <transaction> <operation> <source> [options]
add_operation() {
  local tx=$1 operation=$2 source=$3
  shift 3
  stellar tx operation add "$operation" --source-account "$source" --build-only "$@" "$tx"
}

# issuer_operation <transaction source> <operation> [options]: the transaction
# belongs to one account and its only operation to the issuer. This is how the
# compliance service works: it never uses the issuer's sequence number.
issuer_operation() {
  local operation=$2 source
  source=$(address "$1")
  shift 2
  new_tx "$operation" "$source" "$@" | stellar tx decode \
    | jq -c --arg issuer "$(address issuer)" '.tx.tx.operations[0].source_account = $issuer' | stellar tx encode
}

record() { printf '%s\t%s\t%s\t%s\n' "$(date -u +%FT%TZ)" "$1" "$2" "$3" >> "$LOG"; }
recorded() { cut -f2 "$LOG" | grep -qxF "$1"; }
# The last transaction hash recorded under a label.
recorded_hash() { awk -F '\t' -v label="$1" '$2 == label { hash = $4 } END { print hash }' "$LOG"; }

sign() {
  local tx=$1 signer
  shift
  for signer in "$@"; do
    tx=$(stellar tx sign --quiet --sign-with-key "$(key "$signer")" "$tx")
  done
  echo "$tx"
}

# submit <label> <transaction> <signer>...
submit() {
  local label=$1 tx hash output
  tx=$(sign "${@:2}")
  hash=$(stellar tx hash "$tx")
  if ! output=$(stellar tx send "$tx" 2>&1); then
    echo "$output" >&2
    die "$label failed ($hash)"
  fi
  record "$label" success "$hash"
  info "$label: $hash"
}

# expect_failure <label> <result code> <transaction> <signer>...
# Passes only when the network rejects the transaction with that exact code.
expect_failure() {
  local label=$1 code=$2 tx hash output
  tx=$(sign "${@:3}")
  hash=$(stellar tx hash "$tx")
  if output=$(stellar tx send "$tx" 2>&1); then
    die "$label was accepted, expected $code ($hash)"
  fi
  if ! grep -qw "$code" <<< "$output"; then
    echo "$output" >&2
    die "$label failed for another reason, expected $code ($hash)"
  fi
  record "$label" "$code" "$hash"
  info "$label: rejected with $code ($hash)"
}

# Public addresses only. verify.sh needs nothing else, so anyone can run it.
weighted() {
  local weight=$1 role
  shift
  for role in "$@"; do
    jq -n --arg role "$role" --arg key "$(address "$role")" --argjson weight "$weight" \
      '{role: $role, key: $key, weight: $weight}'
  done
}
issuer_signers() {
  {
    weighted "$OPERATIONAL_WEIGHT" "${OPERATIONAL_KEYS[@]}"
    weighted "$COLD_WEIGHT" "${COLD_KEYS[@]}"
    weighted "$COMPLIANCE_WEIGHT" compliance
  } | jq -s .
}

# check_issuer_setup <transaction> <operations> <master weight>: stops unless the
# transaction gives the issuer exactly these six signers and thresholds. Called
# before signing, because a list cut short by a failed process, which does not
# always stop a script, could leave the issuer without enough signers.
check_issuer_setup() {
  local role key weight expected="" actual
  for role in "${OPERATIONAL_KEYS[@]}" "${COLD_KEYS[@]}" compliance; do
    case $role in
      operational-*) weight=$OPERATIONAL_WEIGHT ;;
      cold-*) weight=$COLD_WEIGHT ;;
      compliance) weight=$COMPLIANCE_WEIGHT ;;
    esac
    key=$(address "$role") || die "no key for $role"
    [[ "$key" =~ ^G[A-Z2-7]{55}$ ]] || die "invalid address for $role: $key"
    [[ "$expected" != *"$key"* ]] || die "$role has the same address as another signer"
    expected+="$key $weight"$'\n'
  done
  expected+="$2 operations, master $3, thresholds $ISSUER_LOW $ISSUER_MEDIUM $ISSUER_HIGH"
  actual=$(stellar tx decode "$1" | jq -r '.tx.tx.operations | length as $count | .[].body.set_options
    | (select(.signer) | "\(.signer.key) \(.signer.weight)"),
      (select(.high_threshold != null)
        | "\($count) operations, master \(.master_weight), thresholds \(.low_threshold) \(.med_threshold) \(.high_threshold)")') \
    || die "the transaction cannot be read, nothing was signed"
  [[ "$actual" == "$expected" ]] || die "unexpected transaction, nothing was signed: $actual"
}

issuer_thresholds() {
  jq -nc --argjson low "$ISSUER_LOW" --argjson medium "$ISSUER_MEDIUM" --argjson high "$ISSUER_HIGH" \
    '{low: $low, medium: $medium, high: $high}'
}
