#!/usr/bin/env bash
# Authorizes a contract account with set_authorized, pays it, removes the
# authorization and pays it again. The token's administrator is the issuer and a
# contract call needs its medium threshold: two operational keys, never the
# compliance key. Deploys the local build of the test contract. It can run again.
source "$(dirname "$0")/oracle-lib.sh" # for the contract call helpers

wasm="$ROOT/artifacts/test/test_contract_account.wasm"
[[ -f "$wasm" ]] || die "no build at $wasm, run make build-test-contracts first"
token=$(stellar contract id asset --asset "$(asset)")
issuer=$(address issuer)
distribution=$(address distribution)

# The address depends only on the deployer and this salt.
salt=$(sha256sum "$wasm" | cut -d' ' -f1)
holder=$(stellar contract id wasm --salt "$salt" --source-account "$(address operational-1)")
if [[ $(stellar ledger entry fetch contract-data --contract "$holder" --instance | jq '.entries | length') == 0 ]]; then
  stellar contract upload --quiet --wasm "$wasm" --optimize=false --source-account "$(key operational-1)" \
    --inclusion-fee 10000 > /dev/null
  tx=$(stellar contract deploy --quiet --wasm "$wasm" --optimize=false --salt "$salt" \
    --source-account "$(address operational-1)" --inclusion-fee 10000 --build-only)
  submit "deploy contract account (${holder:0:8})" \
    "$(stellar tx simulate --quiet --source-account "$(address operational-1)" "$tx")" operational-1
fi
info "contract account: $holder"

read_token() { stellar contract invoke --quiet --id "$token" --source-account "$issuer" --send no -- "$@" | jq -r .; }
authorized() { read_token authorized --id "$holder"; }
holder_balance() { read_token balance --id "$holder"; }
set_authorized() { prepare "$token" "$1" set_authorized --id "$holder" --authorize "$2"; }
transfer() { prepare "$token" distribution transfer --from "$distribution" --to "$holder" --amount "$UNIT"; }
label() { echo "$1 (${holder:0:8})"; }
NOT_AUTHORIZED='"contract":11' # BalanceDeauthorizedError of the Stellar Asset Contract

submit "$(label "authorize contract account")" "$(set_authorized issuer true)" operational-1 operational-2
[[ $(authorized) == true ]] || die "the contract account is not authorized"
before=$(holder_balance)
submit "$(label "pay authorized contract account")" "$(transfer)" payment
[[ $(holder_balance) == $((before + UNIT)) ]] || die "the contract account did not receive the payment"

# Prepared while the account is authorized, because the CLI does not prepare a
# call that would fail. Sent after the revocation, so the network refuses it.
late=$(transfer)
submit "$(label "revoke contract account")" "$(set_authorized issuer false)" operational-1 operational-2
[[ $(authorized) == false ]] || die "the contract account is still authorized"
expect_rejection "$(label "pay revoked contract account")" "$NOT_AUTHORIZED" "$late" payment
[[ $(holder_balance) == $((before + UNIT)) ]] || die "a refused payment changed the balance"

# The compliance key alone, on both ways to authorize a contract call: as signer
# of the issuer's transaction, refused on submission, and as signer of the
# issuer's authorization inside its own transaction, refused in the ledger.
expect_failure "$(label "compliance key calls set_authorized for the issuer")" OpBadAuth "$(set_authorized issuer true)" compliance
expect_rejection "$(label "compliance key signs the issuer's authorization")" '"auth":"invalid_action"' \
  "$(authorize "$(set_authorized compliance true)" issuer compliance)" compliance
# The network gives one error for every refused signature. Its events say why.
stellar tx fetch events --hash "$(recorded_hash "$(label "compliance key signs the issuer's authorization")")" --output json \
  | grep -q "signature weight is lower than threshold" || die "the signature was refused for another reason"
[[ $(authorized) == false ]] || die "the compliance key authorized the contract account"

echo "set_authorized follows the rules on $holder"
