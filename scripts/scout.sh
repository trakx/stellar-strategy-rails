#!/usr/bin/env bash
# Scout static analysis. Runs inside the Scout image (make scout), on a copy of
# the source, and fails on any finding.
set -euo pipefail

cp -r /src/Cargo.toml /src/Cargo.lock /src/rust-toolchain.toml /src/contracts /scoutme/
cd /scoutme
# Scout exits with 0 even when it finds something. It creates FAIL when it
# starts and removes it only after a complete run without findings.
cargo scout-audit --local-detectors /scout-audit/nightly --scout-source /scout-audit \
  --output-format md --output-path /tmp/report.md --cicd /tmp
cat /tmp/report.md
[[ ! -e /tmp/FAIL ]] || { echo "error: Scout reported findings" >&2; exit 1; }
echo "ok  Scout: no findings"
