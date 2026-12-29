#!/usr/bin/env bash
# Scout static analysis. Runs inside the Scout image (make scout), on a copy of
# the source, and fails on any finding.
set -euo pipefail

cp -r /src/Cargo.toml /src/Cargo.lock /src/rust-toolchain.toml /src/contracts /src/test-contracts /scoutme/
# Scout 0.3.19 installs the latest dylint-link, whose dependencies no longer build
# with its own compiler. Install the version from its lock file instead. This
# changes no detector.
crates=/scout-audit/apps/cargo-scout-audit/crates
sed -i 's/\.arg("dylint-link")/.args(["--locked", "dylint-link@6.3.0"])/' "$crates/cargo-scout-audit/build.rs"
grep -q 'dylint-link@6.3.0' "$crates/cargo-scout-audit/build.rs"

# Scout also builds its driver without a lock file. Prefer the dependency versions
# that its compiler supports.
export CARGO_RESOLVER_INCOMPATIBLE_RUST_VERSIONS=fallback

# Scout hides the compiler errors of this helper. Build it first to see them.
(cd "$crates/scout-driver" && cargo build --release --quiet)
cd /scoutme
# Scout exits with 0 even when it finds something. It creates FAIL when it
# starts and removes it only after a complete run without findings.
cargo scout-audit --local-detectors /scout-audit/nightly --scout-source /scout-audit \
  --output-format md --output-path /tmp/report.md --cicd /tmp
cat /tmp/report.md
[[ ! -e /tmp/FAIL ]] || { echo "error: Scout reported findings" >&2; exit 1; }
echo "ok  Scout: no findings"
