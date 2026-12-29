# shellcheck shell=bash disable=SC2034 # the scripts that source this file use the variables
# Settings and helpers for the oracle scripts. Sourced, never executed.
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

# Circle's USDC on testnet:
# https://developers.circle.com/stablecoins/usdc-contract-addresses
USDC=USDC:GBBD47IF6LWK7P7MDEVSCWR7DPUWV3NY3DTQEVFL4NAT4AQH3ZLLFLA5

# The feed definition can never change after deployment.
ORACLE_DECIMALS=14
ORACLE_TIME_STEP=60
ONE_USDC=100000000000000 # 1 USDC with 14 decimals

# Testnet values. Before mainnet, set the maximum change and the minimum
# interval together, from the strategy's price history: with a short interval, a
# stolen publisher key can move the price in many small jumps.
STALE_AFTER=$((26 * 3600))
MAX_CHANGE_BPS=2000 # 20%
MIN_INTERVAL=600
HISTORY_SIZE=30
# Dev uses the shortest delay the contract accepts, to test a real upgrade.
if [[ "$ENVIRONMENT" == dev ]]; then UPGRADE_DELAY=$((24 * 3600)); else UPGRADE_DELAY=$((48 * 3600)); fi

oracle_feed() {
  jq -nc --arg base "$(stellar contract id asset --asset "$USDC")" \
    --arg quote "$(stellar contract id asset --asset "$(asset)")" \
    --argjson decimals "$ORACLE_DECIMALS" --argjson resolution "$ORACLE_TIME_STEP" \
    '{base: {Stellar: $base}, quote: {Stellar: $quote}, decimals: $decimals, resolution: $resolution}'
}
oracle_config() {
  jq -nc --argjson stale "$STALE_AFTER" --argjson change "$MAX_CHANGE_BPS" --argjson interval "$MIN_INTERVAL" \
    --argjson history "$HISTORY_SIZE" --argjson delay "$UPGRADE_DELAY" \
    '{staleness_threshold: $stale, max_deviation_bps: $change, min_submission_interval: $interval,
      history_size: $history, upgrade_timelock: $delay}'
}

# oracle_address <feed|checks>: the most recent deployment under that name.
oracle_address() {
  [[ -f "$ORACLE_DEPLOYMENT" ]] || die "no deployment file at $ORACLE_DEPLOYMENT, run 05-oracle.sh first"
  jq -er --arg name "$1" '[.deployments[] | select(.contract == $name)] | last | .address' "$ORACLE_DEPLOYMENT"
}
# read_oracle <contract> <function>: simulated, never signed or sent.
read_oracle() {
  stellar contract invoke --quiet --id "$1" --source-account "$(jq -r .roles.admin "$ORACLE_DEPLOYMENT")" --send no -- "$2"
}

# prepare <contract> <role> <function> [arguments]: a simulated, unsigned
# transaction. Preparing and sending are separate because the CLI does not send
# a call that fails its simulation, and a rejection needs a transaction hash.
prepare() {
  local contract=$1 source tx
  source=$(address "$2")
  shift 2
  tx=$(stellar contract invoke --quiet --id "$contract" --source-account "$source" --inclusion-fee 10000 --build-only -- "$@")
  stellar tx simulate --quiet --source-account "$source" "$tx"
}

hex() { od -An -tx1 -v | tr -d ' \n'; }

# authorize <transaction> <role> [signer]: signs the authorization entry of an
# account that is not the transaction source, with its own key or with one signer
# of that account. The CLI signs such an entry only when the account is also an
# argument of the function, and here it is not.
authorize() {
  local role=$2 signer=${3:-$2} json entry expiration preimage payload public signature
  json=$(stellar tx decode "$1")
  entry=$(jq -ce --arg address "$(address "$role")" '
    .tx.tx.operations[0].body.invoke_host_function.auth[]
    | select(.credentials | type == "object" and .address.address == $address)' <<< "$json") \
    || die "the transaction needs no authorization from $role"
  expiration=$(($(stellar ledger latest --output json | jq .sequence) + 60)) # about five minutes
  preimage=$(jq -c --arg network "$(printf %s "$STELLAR_NETWORK_PASSPHRASE" | sha256sum | cut -d' ' -f1)" \
    --argjson expiration "$expiration" \
    '{soroban_authorization: {network_id: $network, nonce: .credentials.address.nonce,
      signature_expiration_ledger: $expiration, invocation: .root_invocation}}' <<< "$entry")

  payload=$(mktemp)
  stellar xdr encode --type HashIdPreimage --input json --output single-base64 <<< "$preimage" \
    | base64 -d | openssl dgst -sha256 -binary > "$payload"
  # A secret key is a version byte, 32 bytes of seed and a checksum. OpenSSL
  # reads the seed behind the fixed header of a PKCS#8 Ed25519 key. The key goes
  # through a pipe: never to disk, never to the process list.
  signature=$(openssl pkeyutl -sign -rawin -in "$payload" -keyform DER -inkey <(
    printf '\x30\x2e\x02\x01\x00\x30\x05\x06\x03\x2b\x65\x70\x04\x22\x04\x20'
    stellar keys secret "$(key "$signer")" | base32 -d | tail -c +2 | head -c 32
  ) | hex)
  rm "$payload"
  public=$(address "$signer" | base32 -d | tail -c +2 | head -c 32 | hex)

  jq -c --arg address "$(address "$role")" --argjson expiration "$expiration" --arg public "$public" --arg signature "$signature" '
    (.tx.tx.operations[0].body.invoke_host_function.auth[].credentials
      | select(type == "object" and .address.address == $address) | .address)
    |= (.signature_expiration_ledger = $expiration
        | .signature = {vec: [{map: [
            {key: {symbol: "public_key"}, val: {bytes: $public}},
            {key: {symbol: "signature"}, val: {bytes: $signature}}]}]})' <<< "$json" | stellar tx encode
}

# expect_rejection <label> <error> <transaction> <signer>...
# Passes only when the transaction enters the ledger and fails there with that
# exact error, so that the hash has an explorer page.
expect_rejection() {
  expect_failure "$@"
  stellar tx fetch result --hash "$(recorded_hash "$1")" | jq -e '.result.tx_failed' > /dev/null \
    || die "$1 did not enter the ledger"
}
