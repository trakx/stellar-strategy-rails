#!/usr/bin/env bash
# Creates the keys of one environment and run, and funds their testnet accounts.
# Existing keys and accounts are left as they are.
source "$(dirname "$0")/lib.sh"

create_key() {
  if ! stellar keys address "$(key "$1")" > /dev/null 2>&1; then
    stellar keys generate --quiet "$(key "$1")"
  fi
}

for role in "${UNFUNDED_KEYS[@]}"; do
  create_key "$role"
  info "$role key, not funded: $(address "$role")"
done

for role in "${ACCOUNTS[@]}" "${SIGNERS[@]}" "${ORACLE_ROLES[@]}"; do
  create_key "$role"
  address=$(address "$role")
  if [[ -n $(account "$address") ]]; then
    info "$role exists: $address"
  else
    stellar keys fund --quiet "$(key "$role")"
    info "$role created: $address"
  fi
done
