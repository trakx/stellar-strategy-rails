#!/usr/bin/env bash
# Opens two investor trustlines, authorizes only the first, and pays both.
source "$(dirname "$0")/lib.sh"

issuer=$(address issuer)
distribution=$(address distribution)
authorized=$(address investor-a)
unauthorized=$(address investor-b)

for investor in investor-a investor-b; do
  if [[ -z $(trustline "$(address "$investor")" "$(asset)") ]]; then
    tx=$(new_tx change-trust "$(address "$investor")" --line "$(asset)")
    submit "open trustline $investor" "$tx" "$investor"
  fi
done

if ! is_authorized "$authorized" "$(asset)"; then
  tx=$(new_tx set-trustline-flags "$issuer" --trustor "$authorized" --asset "$(asset)" --set-authorize)
  submit "authorize investor-a" "$tx" compliance
fi

if [[ $(balance "$authorized" "$(asset)") == 0 ]]; then
  tx=$(new_tx payment "$distribution" --destination "$authorized" --asset "$(asset)" --amount "$INVESTOR_PAYMENT")
  submit "pay authorized investor" "$tx" payment
fi

if ! recorded "pay unauthorized investor"; then
  tx=$(new_tx payment "$distribution" --destination "$unauthorized" --asset "$(asset)" --amount "$INVESTOR_PAYMENT")
  expect_failure "pay unauthorized investor" NotAuthorized "$tx" payment
fi

jq -n \
  --arg environment "$ENVIRONMENT" --argjson run "$RUN" --arg code "$ASSET_CODE" --arg domain "$HOME_DOMAIN" \
  --arg issuer "$issuer" --arg contract "$(stellar contract id asset --asset "$(asset)")" \
  --arg distribution "$distribution" --arg authorized "$authorized" --arg unauthorized "$unauthorized" \
  --argjson issuer_signers "$(issuer_signers)" --argjson issuer_thresholds "$(issuer_thresholds)" \
  --argjson distribution_signers "$( (weighted 3 payment; weighted 2 "${OPERATIONAL_KEYS[@]}") | jq -s .)" \
  '{network: "testnet", environment: $environment, run: $run, assetCode: $code, homeDomain: $domain,
    contract: $contract,
    issuer: {address: $issuer, thresholds: $issuer_thresholds, signers: $issuer_signers},
    distribution: {address: $distribution, signers: $distribution_signers},
    testInvestors: {authorized: $authorized, unauthorized: $unauthorized}}' > "$DEPLOYMENT"
info "addresses written to ${DEPLOYMENT#"$ROOT"/}"
