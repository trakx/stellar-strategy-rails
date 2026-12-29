#!/usr/bin/env bash
# Reads the chain and compares it with the deployment file. Needs no key and
# sends no transaction.
source "$(dirname "$0")/lib.sh"

[[ -f "$DEPLOYMENT" ]] || die "no deployment file at $DEPLOYMENT"
field() { jq -r "$1" "$DEPLOYMENT"; }

check() {
  local label=$1 expected=$2 actual=$3
  [[ "$expected" == "$actual" ]] || die "$label: expected $expected, got $actual"
  echo "ok  $label: $actual"
}
expected_signers() { jq -c "[.$1.signers[] | {key, weight}] | sort_by(.key)" "$DEPLOYMENT"; }
actual_signers() { jq -c '[.signers[] | {key, weight}] | sort_by(.key)' <<< "$1"; }

issuer=$(field .issuer.address)
distribution=$(field .distribution.address)
authorized=$(field .testInvestors.authorized)
unauthorized=$(field .testInvestors.unauthorized)
asset="$(field .assetCode):$issuer"

entry=$(account "$issuer")
check "issuer flags (required, revocable, clawback)" "$ISSUER_FLAGS" "$(jq -r .flags <<< "$entry")"
check "issuer home domain" "$(field .homeDomain)" "$(jq -r .home_domain <<< "$entry")"
read -r low medium high < <(jq -r '.issuer.thresholds | "\(.low) \(.medium) \(.high)"' "$DEPLOYMENT")
thresholds=$(printf '00%02x%02x%02x' "$low" "$medium" "$high")
check "issuer thresholds (master, low, medium, high)" "$thresholds" "$(jq -r .thresholds <<< "$entry")"
check "issuer signers" "$(expected_signers issuer)" "$(actual_signers "$entry")"

entry=$(account "$distribution")
check "distribution thresholds (master, low, medium, high)" "$DISTRIBUTION_THRESHOLDS" "$(jq -r .thresholds <<< "$entry")"
check "distribution signers" "$(expected_signers distribution)" "$(actual_signers "$entry")"

entry=$(trustline "$distribution" "$asset")
check "distribution trustline limit" "$DISTRIBUTION_CAP" "$(jq -r .limit <<< "$entry")"
check "distribution can be clawed back" true "$(jq -r '(.flags / 4 | floor) % 2 == 1' <<< "$entry")"

contract=$(field .contract)
check "contract address" "$(stellar contract id asset --asset "$asset")" "$contract"
# Read-only calls: simulated from the issuer address, never signed or sent.
read_contract() { stellar contract invoke --quiet --id "$contract" --source-account "$issuer" --send no -- "$1" | jq -r .; }
check "contract administrator" "$issuer" "$(read_contract admin)"
check "contract decimals" 7 "$(read_contract decimals)"

check "authorized investor" 1 "$(trustline "$authorized" "$asset" | jq '.flags % 2')"
check "authorized investor holds the token" true "$( (($(balance "$authorized" "$asset") > 0)) && echo true || echo false)"
check "unauthorized investor" 0 "$(trustline "$unauthorized" "$asset" | jq '.flags % 2')"
check "unauthorized investor balance" 0 "$(balance "$unauthorized" "$asset")"
