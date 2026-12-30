#!/usr/bin/env bash
# Gives an existing issuer the compliance signer: new weights, one new key that
# reaches only the low threshold, new thresholds. One transaction, signed by the
# two cold keys. New issuers get the same setup from 02-token.sh.
source "$(dirname "$0")/lib.sh"
"$ROOT/scripts/testnet/signer-rules.sh"

issuer=$(address issuer)
[[ $(jq -r .issuer.address "$DEPLOYMENT") == "$issuer" ]] || die "$DEPLOYMENT is about another issuer"
signers_of() { jq -Sc '[.[] | {key, weight}] | sort_by(.key)'; }
on_chain() { account "$issuer" | jq "$1"; }

if [[ $(on_chain .thresholds) == "\"$ISSUER_THRESHOLDS\"" ]]; then
  info "issuer already has the compliance signer"
else
  # Start only from the exact setup this was designed for.
  before=$({ weighted 3 "${OPERATIONAL_KEYS[@]}"; weighted 5 "${COLD_KEYS[@]}"; } | jq -s . | signers_of)
  [[ $(on_chain .thresholds) == '"0006060a"' ]] || die "unexpected thresholds: $(on_chain .thresholds)"
  [[ $(on_chain .signers | signers_of) == "$before" ]] || die "unexpected signers: $(on_chain .signers)"
  [[ -n $(account "$(address compliance)") ]] || die "no compliance account, run 01-accounts.sh first"

  # The network checks the signatures against the setup before the transaction,
  # then applies all of it or nothing. Weights come before thresholds, so that the
  # two cold keys can change the signers at every point of the list as well.
  tx=""
  while read -r signer weight; do
    options=(set-options "$issuer" --signer "$signer" --signer-weight "$weight")
    if [[ -z "$tx" ]]; then tx=$(new_tx "${options[@]}"); else tx=$(add_operation "$tx" "${options[@]}"); fi
  done < <(issuer_signers | jq -r '.[] | "\(.key) \(.weight)"')
  tx=$(add_operation "$tx" set-options "$issuer" \
    --low-threshold "$ISSUER_LOW" --med-threshold "$ISSUER_MEDIUM" --high-threshold "$ISSUER_HIGH")
  check_issuer_setup "$tx" 7 null
  submit "add compliance signer" "$tx" cold-1 cold-2
fi

[[ $(on_chain .signers | signers_of) == "$(issuer_signers | signers_of)" ]] || die "unexpected signers: $(on_chain .signers)"
updated=$(jq --argjson signers "$(issuer_signers)" --argjson thresholds "$(issuer_thresholds)" \
  '.issuer = {address: .issuer.address, thresholds: $thresholds, signers: $signers}' "$DEPLOYMENT")
echo "$updated" > "$DEPLOYMENT"
"$ROOT/scripts/testnet/verify.sh"
