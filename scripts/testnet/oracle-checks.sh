#!/usr/bin/env bash
# Shows on the network that the oracle refuses what it must refuse, then that
# two governance signatures admit the same out-of-bound value. Prices are
# invented. Runs against the "checks" contract, never against the feed.
# Takes about the minimum interval. If it stops halfway, run it again.
source "$(dirname "$0")/oracle-lib.sh"

oracle=$(oracle_address checks)
first=$((100 * ONE_USDC))
normal=$((101 * ONE_USDC))   # +1%
extreme=$((150 * ONE_USDC))  # about +49%, the limit is 20%

# Errors as the CLI prints them: the host's, and the contract's own codes.
NOT_AUTHORIZED='"auth":"invalid_action"'
TOO_FREQUENT='"contract":5'
OUT_OF_BOUND='"contract":6'

# done_before <step>: labels name the contract, so a new one starts again.
label() { echo "$1 (${oracle:0:8})"; }
done_before() { recorded "$(label "$1")"; }
# A little behind the clock: the ledger closes every five seconds, and a
# timestamp ahead of it is refused.
seconds_ago() { echo $(($(date +%s) - $1)); }
stored() { read_oracle "$oracle" latest_reference_value | jq -Sc .; }
unchanged() { [[ "$(stored)" == "$1" ]] || die "a rejected submission changed the stored value: $(stored)"; }

if ! done_before "unauthorized"; then
  before=$(stored)
  tx=$(prepare "$oracle" investor-b submit_reference_value --price "$first" --timestamp "$(seconds_ago 150)")
  expect_rejection "$(label "unauthorized")" "$NOT_AUTHORIZED" "$tx" investor-b
  unchanged "$before"
fi

if ! done_before "too frequent"; then
  [[ $(stored) == null ]] || die "the contract already holds a value, deploy a new one"
  # Both are prepared while the feed is empty. The first makes the second early.
  tx=$(prepare "$oracle" oracle-publisher submit_reference_value --price "$first" --timestamp "$(seconds_ago 150)")
  early=$(prepare "$oracle" oracle-publisher submit_reference_value --price "$normal" --timestamp "$(seconds_ago 30)")
  json=$(stellar tx decode "$early")
  early=$(jq -c --arg next "$(($(jq -r .tx.tx.seq_num <<< "$json") + 1))" '.tx.tx.seq_num = $next' <<< "$json" | stellar tx encode)
  submit "$(label "first value")" "$tx" oracle-publisher
  before=$(stored)
  expect_rejection "$(label "too frequent")" "$TOO_FREQUENT" "$early" oracle-publisher
  unchanged "$before"
fi

wait_for_interval() {
  local age
  age=$(read_oracle "$oracle" reference_value_age | jq -r .)
  if ((age < MIN_INTERVAL + 10)); then
    info "waiting $((MIN_INTERVAL + 10 - age)) seconds for the minimum interval"
    sleep $((MIN_INTERVAL + 10 - age))
  fi
}

if ! done_before "out of bound"; then
  wait_for_interval
  before=$(stored)
  # Prepared with an accepted price, then sent with the extreme one. The price
  # is in the call and in the authorization that the publisher signs.
  tx=$(prepare "$oracle" oracle-publisher submit_reference_value --price "$normal" --timestamp "$(seconds_ago 30)")
  tx=$(stellar tx decode "$tx" | jq -c --arg from "$normal" --arg to "$extreme" \
    'walk(if . == {i128: $from} then {i128: $to} else . end)' | stellar tx encode)
  expect_rejection "$(label "out of bound")" "$OUT_OF_BOUND" "$tx" oracle-publisher
  unchanged "$before"
fi

if ! done_before "normal value"; then
  wait_for_interval
  tx=$(prepare "$oracle" oracle-publisher submit_reference_value --price "$normal" --timestamp "$(seconds_ago 90)")
  submit "$(label "normal value")" "$tx" oracle-publisher
fi

if ! done_before "override with two signatures"; then
  before=$(stored)
  tx=$(prepare "$oracle" oracle-admin submit_reference_value_override --price "$extreme" --timestamp "$(seconds_ago 10)")
  if ! done_before "override with one signature"; then
    expect_rejection "$(label "override with one signature")" "$NOT_AUTHORIZED" "$tx" oracle-admin
    unchanged "$before"
    tx=$(prepare "$oracle" oracle-admin submit_reference_value_override --price "$extreme" --timestamp "$(seconds_ago 10)")
  fi
  submit "$(label "override with two signatures")" "$(authorize "$tx" oracle-co-admin)" oracle-admin
  [[ $(stored | jq -r .price) == "$extreme" ]] || die "the override was not stored: $(stored)"
fi

stellar tx fetch events --hash "$(recorded_hash "$(label "override with two signatures")")" --output json \
  | jq -e '[.contract_events | .. | objects | select(.key?.symbol? == "overridden") | .val.bool] == [true]' > /dev/null \
  || die "the event of the override does not say overridden: true"

echo "all checks hold on $oracle"
grep -F "(${oracle:0:8})" "$LOG" | cut -f2-
