#!/usr/bin/env bash
# Sends the network one transaction for every set of the six issuer signers and
# every threshold: 64 sets, three operations that change nothing. The expected
# answer comes from the rules in words, not from the weights. Runs on dev only.
source "$(dirname "$0")/lib.sh"
[[ "$ENVIRONMENT" == dev ]] || die "the signer tests run on dev only"

issuer=$(address issuer)
# Heaviest first, so that a set with no key to spare uses all its signatures.
KEYS=("${COLD_KEYS[@]}" "${OPERATIONAL_KEYS[@]}" compliance)
domain=$(account "$issuer" | jq -r .home_domain)

# The transaction source is another funded account, one per threshold. It signs
# first, so the keys under test only count for the operation of the issuer.
low() { issuer_operation "$1" set-trustline-flags --trustor "$(address investor-a)" --asset "$(asset)" --set-authorize; }
medium() { issuer_operation "$1" set-options --home-domain "$domain"; }
high() { issuer_operation "$1" set-options --signer "$(address cold-2)" --signer-weight "$COLD_WEIGHT"; }

# allowed <threshold> <operational keys> <cold keys> <compliance keys>
allowed() {
  case $1 in
    low) (($2 + $3 + $4 >= 1)) ;;
    medium) (($2 + $3 >= 2)) ;;
    high) (($3 == 2 || ($3 == 1 && $2 >= 2))) ;;
  esac
}

# spare <threshold> <operational keys> <cold keys> <compliance keys>: true when
# the set stays allowed without its lightest key.
spare() {
  if (($4)); then allowed "$1" "$2" "$3" 0; elif (($2)); then allowed "$1" $(($2 - 1)) "$3" 0; else allowed "$1" 0 $(($3 - 1)) 0; fi
}

run() {
  local threshold=$1 source=$2 set i keys counts tx output expected accepted=0 refused=0
  for ((set = 0; set < 64; set++)); do
    keys=()
    for i in "${!KEYS[@]}"; do ((set >> i & 1)) && keys+=("${KEYS[i]}"); done
    counts=($(((set >> 2 & 1) + (set >> 3 & 1) + (set >> 4 & 1))) $(((set & 1) + (set >> 1 & 1))) $((set >> 5 & 1)))
    if ! allowed "$threshold" "${counts[@]}"; then
      expected=OpBadAuth
    elif spare "$threshold" "${counts[@]}"; then
      expected=TxBadAuthExtra
    else
      expected=accepted
    fi
    tx=$(sign "$("$threshold" "$source")" "$source" "${keys[@]}")
    if output=$(stellar tx send "$tx" 2>&1); then output=accepted; fi
    grep -qw "$expected" <<< "$output" || die "$threshold threshold, signers [${keys[*]}]: expected $expected, got $output"
    if [[ "$expected" == accepted ]]; then accepted=$((accepted + 1)); else refused=$((refused + 1)); fi
  done
  echo "ok  $threshold threshold: 64 sets of signers, $accepted accepted, $refused refused"
}

run low investor-a & pids=($!)
run medium investor-b & pids+=($!)
run high payment & pids+=($!)
for pid in "${pids[@]}"; do wait "$pid"; done
echo "all sets of signers follow the rules"
