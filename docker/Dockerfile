# Build and test environment for the Soroban contracts.
#
# Nothing in this repository requires a local Rust or Stellar toolchain: the
# image below is the toolchain. See the Makefile for the entry points.
FROM rust:1.91-slim

# Resolve the pinned toolchain at image build time so that cargo does not
# re-sync it on every container start. `rustup show` alone does not reliably
# materialise the targets and components declared in rust-toolchain.toml, so
# they are installed explicitly.
COPY rust-toolchain.toml /tmp/rust-toolchain.toml
RUN cd /tmp \
    && rustup show \
    && rustup target add wasm32v1-none \
    && rustup component add rustfmt clippy \
    && rm rust-toolchain.toml

# jq and shellcheck serve the testnet scripts (scripts/testnet); libdbus and
# libudev are runtime dependencies of the Stellar CLI.
RUN apt-get update \
    && apt-get install -y --no-install-recommends ca-certificates curl jq libdbus-1-3 libudev1 shellcheck \
    && rm -rf /var/lib/apt/lists/*

# Pinned Stellar CLI, verified against the digests published with the release.
ARG STELLAR_CLI_VERSION=30.1.0
RUN set -eu; \
    case "$(uname -m)" in \
      x86_64)  sha=3b63e324c205273d06bced9a629b8b797b39bd160c75badfc261cebf0fcba67b ;; \
      aarch64) sha=d2cd5fae943762bd0546e76c533e73e6948d1e6bd6f07b64d5dd016cce88eb4f ;; \
      *) echo "unsupported architecture: $(uname -m)" >&2; exit 1 ;; \
    esac; \
    file="stellar-cli-${STELLAR_CLI_VERSION}-$(uname -m)-unknown-linux-gnu.tar.gz"; \
    curl -fsSLo /tmp/stellar.tar.gz "https://github.com/stellar/stellar-cli/releases/download/v${STELLAR_CLI_VERSION}/${file}"; \
    echo "${sha}  /tmp/stellar.tar.gz" | sha256sum -c -; \
    tar -xzf /tmp/stellar.tar.gz -C /usr/local/bin stellar; \
    rm /tmp/stellar.tar.gz

WORKDIR /work
