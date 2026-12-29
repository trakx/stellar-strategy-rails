#!/usr/bin/env bash
# Creates the keys of one environment and run, and funds their testnet accounts.
source "$(dirname "$0")/lib.sh"

for role in "${ACCOUNTS[@]}" "${SIGNERS[@]}" "${ORACLE_ROLES[@]}"; do
  if ! stellar keys address "$(key "$role")" > /dev/null 2>&1; then
    stellar keys generate --quiet "$(key "$role")"
  fi
  address=$(address "$role")
  if [[ -n $(account "$address") ]]; then
    info "$role exists: $address"
  else
    stellar keys fund --quiet "$(key "$role")"
    info "$role created: $address"
  fi
done
