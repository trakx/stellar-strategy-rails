#!/usr/bin/env bash
# Configures the issuer, then deploys the Stellar Asset Contract of the token.
source "$(dirname "$0")/lib.sh"

issuer=$(address issuer)

# Flags, domain, signers and thresholds go in one transaction, so the issuer is
# never half configured. The flags must be set before any trustline exists:
# clawback does not apply to trustlines opened earlier.
case $(account "$issuer" | jq -r .thresholds) in
  "$ISSUER_THRESHOLDS")
    info "issuer already configured"
    ;;
  01000000)
    tx=$(new_tx set-options "$issuer" --set-required --set-revocable --set-clawback-enabled \
      ${HOME_DOMAIN:+--home-domain "$HOME_DOMAIN"})
    while read -r signer weight; do
      tx=$(add_operation "$tx" set-options "$issuer" --signer "$signer" --signer-weight "$weight")
    done < <(issuer_signers | jq -r '.[] | "\(.key) \(.weight)"')
    tx=$(add_operation "$tx" set-options "$issuer" --master-weight 0 \
      --low-threshold "$ISSUER_LOW" --med-threshold "$ISSUER_MEDIUM" --high-threshold "$ISSUER_HIGH")
    check_issuer_setup "$tx" 8 0
    submit "configure issuer" "$tx" issuer
    ;;
  0006060a) die "issuer without the compliance signer, run add-compliance-signer.sh first" ;;
  *) die "issuer has unexpected thresholds: $(account "$issuer")" ;;
esac

# Anyone may deploy this contract. The issuer becomes its administrator.
contract=$(stellar contract id asset --asset "$(asset)")
if [[ $(stellar ledger entry fetch contract-data --contract "$contract" --instance | jq '.entries | length') == 0 ]]; then
  output=$(stellar contract asset deploy --asset "$(asset)" --source-account "$(key operational-1)" 2>&1) \
    || die "contract deployment failed: $output"
  hash=$(grep -oE '\b[0-9a-f]{64}\b' <<< "$output" | head -1)
  record "deploy contract" success "$hash"
  info "contract deployed: $contract ($hash)"
else
  info "contract already deployed: $contract"
fi
