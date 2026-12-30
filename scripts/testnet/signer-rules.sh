#!/usr/bin/env bash
# Checks the issuer weights and thresholds of lib.sh against the rules they must
# give, for every set of the six signers. Pure arithmetic: no key, no network.
source "$(dirname "$0")/lib.sh"

failures=0
sets=0
for operational in 0 1 2 3; do
  for cold in 0 1 2; do
    for compliance in 0 1; do
      weight=$((operational * OPERATIONAL_WEIGHT + cold * COLD_WEIGHT + compliance * COMPLIANCE_WEIGHT))
      people=$((operational + cold))
      # The rules in words: any key authorizes; two people issue or claw back;
      # changing signers needs two cold keys, or one cold and two operational.
      low=$((people + compliance >= 1))
      medium=$((people >= 2))
      high=$((cold == 2 || (cold == 1 && operational >= 2)))
      actual="$((weight >= ISSUER_LOW)) $((weight >= ISSUER_MEDIUM)) $((weight >= ISSUER_HIGH))"
      if [[ "$actual" != "$low $medium $high" ]]; then
        echo "error: $operational operational, $cold cold, $compliance compliance: expected $low $medium $high, got $actual" >&2
        failures=$((failures + 1))
      fi
      # Keys of one kind weigh the same: 3 or 1 ways to pick operational keys,
      # 2 or 1 ways to pick cold keys.
      sets=$((sets + (operational % 3 ? 3 : 1) * (cold == 1 ? 2 : 1)))
    done
  done
done
((sets == 64)) || die "expected 64 sets of signers, counted $sets"
((failures == 0)) || die "the weights break the signer rules"
echo "ok  signer rules hold for all $sets sets"
