#!/usr/bin/env bash
# Exercises each signature and balance rule: the allowed case and the forbidden one.
# test-signers.sh goes further on the issuer, with every set of signers.
# Runs on dev only, so the public stage history stays clean.
source "$(dirname "$0")/lib.sh"
[[ "$ENVIRONMENT" == dev ]] || die "the rule tests run on dev only"

here="$ROOT/scripts/testnet"
issuer=$(address issuer)
distribution=$(address distribution)
investor=$(address investor-a)
asset=$(asset)

# Setting a signer to the weight it already has needs the high threshold and
# changes nothing.
same_issuer_signer() { new_tx set-options "$issuer" --signer "$(address cold-2)" --signer-weight "$COLD_WEIGHT"; }
same_distribution_signer() { new_tx set-options "$distribution" --signer "$(address operational-3)" --signer-weight 2; }
claw_back() { new_tx clawback "$issuer" --from "$investor" --asset "$asset" --amount "$UNIT"; }
pay_investor() { new_tx payment "$distribution" --destination "$investor" --asset "$asset" --amount "$UNIT"; }

info "issuer: authorizing an account"
authorize_again() { new_tx set-trustline-flags "$issuer" --trustor "$investor" --asset "$asset" --set-authorize; }
submit "authorize with the compliance key" "$(authorize_again)" compliance
submit "authorize with one operational key" "$(authorize_again)" operational-1
expect_failure "authorize with two operational keys" TxBadAuthExtra "$(authorize_again)" operational-1 operational-2

info "issuer: changing signers"
expect_failure "change issuer signers with three operational keys" OpBadAuth "$(same_issuer_signer)" \
  operational-1 operational-2 operational-3
submit "change issuer signers with one cold and two operational keys" "$(same_issuer_signer)" \
  cold-1 operational-1 operational-2
submit "change issuer signers with two cold keys" "$(same_issuer_signer)" cold-1 cold-2

info "clawback"
expect_failure "claw back with one operational key" OpBadAuth "$(claw_back)" operational-1
before=$(balance "$investor" "$asset")
submit "claw back with two operational keys" "$(claw_back)" operational-1 operational-2
[[ $(balance "$investor" "$asset") == $((before - UNIT)) ]] || die "clawback did not reduce the balance by 1 $ASSET_CODE"

info "disabled master keys"
expect_failure "issuer master key" TxBadAuth "$(claw_back)" issuer
expect_failure "distribution master key" TxBadAuth "$(pay_investor)" distribution

info "distribution: paying"
expect_failure "pay with one operational key" TxBadAuth "$(pay_investor)" operational-1
submit "pay with the payment key" "$(pay_investor)" payment
submit "pay with two operational keys" "$(pay_investor)" operational-1 operational-2

info "distribution: changing signers"
expect_failure "change distribution signers with the payment key" OpBadAuth "$(same_distribution_signer)" payment
submit "change distribution signers with two operational keys" "$(same_distribution_signer)" operational-1 operational-2

info "distribution: cap"
if output=$("$here/refill.sh" 10001 2>&1); then
  die "refill.sh accepted a target above the cap"
fi
grep -q "above the cap" <<< "$output" || die "refill.sh failed for another reason: $output"
info "refill.sh refuses a target above the cap"
"$here/refill.sh" $((DISTRIBUTION_CAP / UNIT))
[[ $(balance "$distribution" "$asset") == "$DISTRIBUTION_CAP" ]] || die "refill.sh did not reach the cap"
"$here/refill.sh" $((DISTRIBUTION_CAP / UNIT)) 2>&1 | grep -q "nothing to issue" || die "a second refill issued again"
tx=$(new_tx payment "$issuer" --destination "$distribution" --asset "$asset" --amount 1)
expect_failure "issue one unit above the cap" LineFull "$tx" operational-1 operational-2

info "running the setup again changes nothing"
sequences() { for role in "${ACCOUNTS[@]}" operational-1; do account "$(address "$role")" | jq -r .seq_num; done; }
before=$(sequences)
for script in 01-accounts 02-token 03-distribution 04-investors; do "$here/$script.sh" 2> /dev/null; done
[[ $(sequences) == "$before" ]] || die "a second execution sent a transaction"

echo "all rules hold"
