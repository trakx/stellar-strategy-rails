# Every target runs inside Docker — no local Rust or Stellar toolchain needed.
#
#   make test    unit tests (native compilation, soroban-sdk testutils)
#   make build   release .wasm for wasm32v1-none, copied to artifacts/
#   make check-names     public names of the built contracts (docs/NAMING.md)
#   make fmt     format
#   make lint    clippy, warnings denied
#   make lint-scripts    shellcheck on the scripts
#   make check-signers   issuer weights against the signer rules, all 64 sets
#   make scout   Scout static analysis, fails on any finding
#   make audit   known vulnerabilities in the dependencies
#
# Testnet token (docs/runbooks/token-issuance.md). ENVIRONMENT is dev or stage,
# and a new RUN number starts again with a new issuer:
#
#   make testnet-setup        accounts, token, distribution, investors
#   make testnet-verify       compare the chain with the deployment file
#   make testnet-refill TARGET=5000
#   make testnet-test-rules   allowed and forbidden cases, dev only
#
# Compliance signer (docs/runbooks/key-management.md):
#
#   make testnet-accounts     only create the missing keys and accounts
#   make testnet-compliance-signer   change the issuer, signed by the two cold keys
#   make testnet-compliance-checks   what the key can and cannot do, contract account
#   make testnet-test-signers        every set of signers on the network, dev only
#
# Testnet oracle (docs/runbooks/oracle.md). On stage, TAG is the release to deploy:
#
#   make testnet-oracle ENVIRONMENT=stage TAG=v0.1.0
#   make testnet-verify-oracle    compare the chain with the deployment file
#   make testnet-oracle-checks    rejections and override, about ten minutes
#   make build-upgrade testnet-oracle-upgrade   dev only: announce the upgrade
#   make testnet-oracle-upgrade                 24 hours later: apply it
#
# The cargo registry and the target directory live in named volumes, so
# rebuilds are incremental and no root-owned files land in the working tree.

IMAGE  := trakx/soroban-build
# Version 0.3.19, pinned by digest. Published for amd64 only: slow on other machines.
SCOUT_IMAGE := coinfabrik/scout:0.3.19@sha256:cd0cf6ae9687a340b8a511449c6594a7618475a94addacfb42ed233dd566647a
# Written into the .wasm, so that anyone can find the build attestation (SEP-55).
SOURCE_REPO := github:trakx/stellar-strategy-rails
CONTRACTS := $(notdir $(patsubst %/Cargo.toml,%,$(wildcard contracts/*/Cargo.toml)))
WASMS := $(foreach contract,$(CONTRACTS),artifacts/$(subst -,_,$(contract)).wasm)
BUILD = stellar contract build --locked --meta source_repo=$(SOURCE_REPO)
# One build per contract, so that test-contracts/ never reaches a release.
build_all = $(DOCKER_RUN) sh -ec '$(foreach contract,$(CONTRACTS),$(BUILD) --package $(contract) $(1);)'

DOCKER_RUN = docker run --rm -t \
	-v "$(CURDIR)":/work \
	-v soroban-cargo-registry:/usr/local/cargo/registry \
	-v soroban-target:/work/target \
	-w /work $(IMAGE)

ENVIRONMENT ?= dev
RUN ?= 1
TAG ?=
CONTRACT ?=

# Keys are written to .stellar/, which Git ignores.
TESTNET_RUN = docker run --rm -t \
	--user "$$(id -u):$$(id -g)" \
	-e ENVIRONMENT="$(ENVIRONMENT)" -e RUN="$(RUN)" \
	-v "$(CURDIR)":/work \
	-w /work $(IMAGE)

.PHONY: image test build build-upgrade build-test-contracts check-names fmt fmt-check lint lint-scripts check-signers \
	scout audit check clean testnet-accounts testnet-setup testnet-verify testnet-refill testnet-test-rules \
	testnet-compliance-signer testnet-compliance-checks testnet-test-signers \
	testnet-oracle testnet-verify-oracle testnet-oracle-checks testnet-oracle-upgrade

image:
	@docker build -q -f docker/Dockerfile -t $(IMAGE) . >/dev/null

test: image
	$(DOCKER_RUN) cargo test

build: image
	$(call build_all,--out-dir artifacts)

build-test-contracts: image
	$(DOCKER_RUN) $(BUILD) --package test-contract-account --out-dir artifacts/test

# The same source with another label, so with another hash: the new code of the
# upgrade test. Build it before announcing.
build-upgrade: image
	$(call build_all,--meta build=upgrade-test --out-dir artifacts/upgrade)

check-names: image
	$(DOCKER_RUN) scripts/check-names.sh $(WASMS)

fmt: image
	$(DOCKER_RUN) cargo fmt --all

fmt-check: image
	$(DOCKER_RUN) cargo fmt --all -- --check

lint: image
	$(DOCKER_RUN) cargo clippy --all-targets -- -D warnings

lint-scripts: image
	$(DOCKER_RUN) shellcheck -x -P scripts/testnet scripts/*.sh scripts/testnet/*.sh

check-signers: image
	$(TESTNET_RUN) scripts/testnet/signer-rules.sh

scout:
	docker run --rm --platform linux/amd64 -e SCOUT_OFFLINE=1 -v "$(CURDIR)":/src:ro \
		--entrypoint /src/scripts/scout.sh $(SCOUT_IMAGE)

# The advisory database is downloaded on every run, so this can start to fail
# without a change in this repository.
audit: image
	$(DOCKER_RUN) cargo audit --deny warnings

check: fmt-check lint lint-scripts check-signers test

testnet-accounts: image
	$(TESTNET_RUN) scripts/testnet/01-accounts.sh

testnet-setup: image
	$(TESTNET_RUN) scripts/testnet/01-accounts.sh
	$(TESTNET_RUN) scripts/testnet/02-token.sh
	$(TESTNET_RUN) scripts/testnet/03-distribution.sh
	$(TESTNET_RUN) scripts/testnet/04-investors.sh

testnet-verify: image
	$(TESTNET_RUN) scripts/testnet/verify.sh

testnet-refill: image
	$(TESTNET_RUN) scripts/testnet/refill.sh "$(TARGET)"

testnet-test-rules: image
	$(TESTNET_RUN) scripts/testnet/test-rules.sh

testnet-compliance-signer: image
	$(TESTNET_RUN) scripts/testnet/add-compliance-signer.sh

testnet-compliance-checks: build-test-contracts
	$(TESTNET_RUN) scripts/testnet/compliance-checks.sh
	$(TESTNET_RUN) scripts/testnet/contract-account-checks.sh

testnet-test-signers: image
	$(TESTNET_RUN) scripts/testnet/test-signers.sh

testnet-oracle: image
	$(TESTNET_RUN) scripts/testnet/01-accounts.sh
	$(TESTNET_RUN) scripts/testnet/05-oracle.sh $(TAG)

testnet-verify-oracle: image
	$(TESTNET_RUN) scripts/testnet/verify-oracle.sh

testnet-oracle-checks: image
	$(TESTNET_RUN) scripts/testnet/oracle-checks.sh

testnet-oracle-upgrade: image
	$(TESTNET_RUN) scripts/testnet/oracle-upgrade.sh $(CONTRACT)

clean:
	docker volume rm -f soroban-target soroban-cargo-registry
	rm -rf artifacts
