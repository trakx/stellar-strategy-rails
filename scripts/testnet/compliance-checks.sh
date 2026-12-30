#!/usr/bin/env bash
# Shows on the network what the compliance key can do alone, and what it cannot.
# Uses a third test investor, who ends without authorization. It can run again.
source "$(dirname "$0")/lib.sh"

issuer=$(address issuer)
distribution=$(address distribution)
investor=$(address investor-c)
asset=$(asset)

set_flags() { issuer_operation compliance set-trustline-flags --trustor "$investor" --asset "$asset" "$@"; }
pay_investor() { new_tx payment "$distribution" --destination "$investor" --asset "$asset" --amount "$UNIT"; }

if [[ -z $(trustline "$investor" "$asset") ]]; then
  submit "open trustline investor-c" "$(new_tx change-trust "$investor" --line "$asset")" investor-c
fi

submit "compliance key authorizes" "$(set_flags --set-authorize)" compliance
is_authorized "$investor" "$asset" || die "investor-c is not authorized"
submit "pay after the authorization" "$(pay_investor)" payment

# Clears the flag completely, so open offers are cancelled too.
submit "compliance key freezes" "$(set_flags --clear-authorize)" compliance
[[ $(trustline "$investor" "$asset" | jq '.flags % 4') == 0 ]] || die "investor-c is not frozen"
expect_failure "pay after the freeze" NotAuthorized "$(pay_investor)" payment
stellar tx fetch result --hash "$(recorded_hash "pay after the freeze")" | jq -e .result.tx_failed > /dev/null \
  || die "the payment did not enter the ledger"

# Refused on submission: these transactions never enter the ledger. The signer
# and threshold keep their current values, so nothing would change if the network
# accepted them.
state() { account "$issuer"; trustline "$investor" "$asset"; trustline "$distribution" "$asset"; }
before=$(state)
expect_failure "compliance key issues" OpBadAuth \
  "$(issuer_operation compliance payment --destination "$distribution" --asset "$asset" --amount "$UNIT")" compliance
expect_failure "compliance key claws back" OpBadAuth \
  "$(issuer_operation compliance clawback --from "$investor" --asset "$asset" --amount "$UNIT")" compliance
expect_failure "compliance key changes a signer" OpBadAuth \
  "$(issuer_operation compliance set-options --signer "$(address compliance)" --signer-weight "$COMPLIANCE_WEIGHT")" compliance
expect_failure "compliance key changes a threshold" OpBadAuth \
  "$(issuer_operation compliance set-options --high-threshold "$ISSUER_HIGH")" compliance
[[ $(state) == "$before" ]] || die "a refused transaction changed the issuer or a balance"

echo "the compliance key authorizes and freezes; it cannot issue, claw back or change the issuer"
