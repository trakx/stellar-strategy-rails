#!/usr/bin/env bash
# Issues tokens until the distribution account holds TARGET EDOT (whole tokens).
# A target, not an amount: running it twice does not issue twice.
source "$(dirname "$0")/lib.sh"

target=${1:-}
[[ "$target" =~ ^[1-9][0-9]*$ ]] || die "usage: refill.sh TARGET, in whole $ASSET_CODE"
target=$((target * UNIT))
((target <= DISTRIBUTION_CAP)) || die "target is above the cap of $((DISTRIBUTION_CAP / UNIT)) $ASSET_CODE"

missing=$((target - $(balance "$(address distribution)" "$(asset)")))
if ((missing <= 0)); then
  info "nothing to issue, the balance already reaches the target"
  exit 0
fi
tx=$(new_tx payment "$(address issuer)" --destination "$(address distribution)" --asset "$(asset)" --amount "$missing")
submit "refill distribution" "$tx" operational-1 operational-2
