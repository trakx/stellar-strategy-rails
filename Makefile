# Every target runs inside Docker — no local Rust or Stellar toolchain needed.
#
#   make test    unit tests (native compilation, soroban-sdk testutils)
#   make build   release .wasm for wasm32v1-none, copied to artifacts/
#   make check-names     public names of the built contracts (docs/NAMING.md)
#   make fmt     format
#   make lint    clippy, warnings denied
#   make lint-scripts    shellcheck on the scripts
#
# Testnet token (docs/runbooks/token-issuance.md). ENVIRONMENT is dev or stage,
# and a new RUN number starts again with a new issuer:
#
#   make testnet-setup        accounts, token, distribution, investors
#   make testnet-verify       compare the chain with the deployment file
#   make testnet-refill TARGET=5000
#   make testnet-test-rules   allowed and forbidden cases, dev only
#
# The cargo registry and the target directory live in named volumes, so
# rebuilds are incremental and no root-owned files land in the working tree.

IMAGE  := trakx/soroban-build
# Written into the .wasm, so that anyone can find the build attestation (SEP-55).
SOURCE_REPO := github:trakx/stellar-strategy-rails
WASMS := $(foreach contract,$(notdir $(wildcard contracts/*)),artifacts/$(subst -,_,$(contract)).wasm)

DOCKER_RUN = docker run --rm -t \
	-v "$(CURDIR)":/work \
	-v soroban-cargo-registry:/usr/local/cargo/registry \
	-v soroban-target:/work/target \
	-w /work $(IMAGE)

ENVIRONMENT ?= dev
RUN ?= 1

# Keys are written to .stellar/, which Git ignores.
TESTNET_RUN = docker run --rm -t \
	--user "$$(id -u):$$(id -g)" \
	-e ENVIRONMENT="$(ENVIRONMENT)" -e RUN="$(RUN)" \
	-v "$(CURDIR)":/work \
	-w /work $(IMAGE)

.PHONY: image test build check-names fmt fmt-check lint lint-scripts check clean \
	testnet-setup testnet-verify testnet-refill testnet-test-rules

image:
	@docker build -q -f docker/Dockerfile -t $(IMAGE) . >/dev/null

test: image
	$(DOCKER_RUN) cargo test

build: image
	$(DOCKER_RUN) stellar contract build --locked --meta source_repo=$(SOURCE_REPO) --out-dir artifacts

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

check: fmt-check lint lint-scripts test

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

clean:
	docker volume rm -f soroban-target soroban-cargo-registry
	rm -rf artifacts
