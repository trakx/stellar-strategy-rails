#!/usr/bin/env bash
# Configures the distribution account, then authorizes it and issues the first tokens.
source "$(dirname "$0")/lib.sh"

issuer=$(address issuer)
distribution=$(address distribution)

# The trustline limit makes the network refuse any balance above the cap.
case $(account "$distribution" | jq -r .thresholds) in
  "$DISTRIBUTION_THRESHOLDS")
    info "distribution already configured"
    ;;
  01000000)
    tx=$(new_tx change-trust "$distribution" --line "$(asset)" --limit "$DISTRIBUTION_CAP")
    tx=$(add_operation "$tx" set-options "$distribution" --signer "$(address payment)" --signer-weight 3)
    for signer in "${OPERATIONAL_KEYS[@]}"; do
      tx=$(add_operation "$tx" set-options "$distribution" --signer "$(address "$signer")" --signer-weight 2)
    done
    tx=$(add_operation "$tx" set-options "$distribution" --master-weight 0 \
      --low-threshold 3 --med-threshold 3 --high-threshold 4)
    submit "configure distribution" "$tx" distribution
    ;;
  *) die "distribution has unexpected thresholds: $(account "$distribution")" ;;
esac

# Authorization and first issuance share one transaction, so running this script
# again can never issue twice. The issuance needs both signatures.
if is_authorized "$distribution" "$(asset)"; then
  info "distribution already authorized and funded"
else
  tx=$(new_tx set-trustline-flags "$issuer" --trustor "$distribution" --asset "$(asset)" --set-authorize)
  tx=$(add_operation "$tx" payment "$issuer" --destination "$distribution" --asset "$(asset)" --amount "$FIRST_ISSUANCE")
  submit "first issuance" "$tx" operational-1 operational-2
fi
