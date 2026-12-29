# Stellar Strategy Rails

Compliant tokenization rails for strategy-based investment products on Stellar, built by [Trakx](https://trakx.io/).

**First use case:** EDO Theory — a tokenized wrapper giving whitelisted investors USDC-based exposure to an automated long/short digital asset strategy, with on-chain Reference Value publication and mint/redeem at that value.

## What this is

Trakx designs rules-based crypto indices (Crypto Tradable Indices) and builds the technology behind tokenized investment products. This repository contains the technical architecture and, as development progresses, the implementation of Trakx's Stellar integration:

- **Restricted strategy token** — Stellar Classic Asset with `AUTH_REQUIRED` / `AUTH_REVOCABLE`: only whitelisted investors can hold it, with compliance enforced at protocol level (no custom smart contracts).
- **USDC mint/redeem at Reference Value** — investors subscribe and redeem in native USDC at the published Reference Value, using an execute-then-mint model (the underlying strategy exposure is adjusted before tokens are issued).
- **On-chain Reference Value publication** — daily Reference Value published as signed on-chain data for transparent, verifiable pricing.
- **Compliance service** — trustline authorization tied to Trakx's existing KYC stack.
- **Investor portal** — wallet-based subscription/redemption via [Stellar Wallets Kit](https://stellarwalletskit.dev/) (Freighter, xBull).

The rails are strategy-agnostic: once validated with EDO, additional tokenized products (e.g., real estate, carbon credits, art) can be onboarded on the same infrastructure.

## Documentation

- [Technical Architecture](docs/ARCHITECTURE.md) — components, account model, flows (onboarding, mint, redeem, Reference Value publication, reconciliation), trust boundaries, and delivery phases.
- [Naming](docs/NAMING.md) — the names in the architecture and the current names in the code.
- [ReferenceValueOracle contract](contracts/reference-value-oracle/README.md) — interface, specification traceability and design notes for the first Soroban contract.
- [Reading the ReferenceValueOracle](docs/REFERENCE_VALUE_ORACLE_TOUR.md) — a walkthrough of the contract for engineers new to Rust or Soroban.
- Runbooks (testnet): [token](docs/runbooks/token-issuance.md), [oracle](docs/runbooks/oracle.md), [keys](docs/runbooks/key-management.md).

## Contracts

Soroban contracts live under `contracts/`, built and tested entirely in Docker —
no local Rust or Stellar toolchain required:

```
make test     # unit tests
make build    # release .wasm for wasm32v1-none
make check    # fmt + clippy + tests
```

| Contract | Phase | Status |
|---|---|---|
| [`reference-value-oracle`](contracts/reference-value-oracle) | 1 | Implemented — SEP-40 price feed, signed publication, on-chain deviation bound, governed upgrade |
| `subscription-escrow` | 2 | Specified ([§4.2](docs/ARCHITECTURE.md)) |
| `evm-account` | 2 | Specified ([§5.1](docs/ARCHITECTURE.md)) |
| `cctp-exit-wrapper` | 2 | Specified ([§8.2](docs/ARCHITECTURE.md)) |

## Delivery phases

| Phase | Scope | Status |
|---|---|---|
| 1 — MVP | Token issuance (testnet), ReferenceValueOracle deployed on testnet, compliance & whitelist service for `G…` and `C…` accounts | Planned |
| 2 — Testnet | SubscriptionEscrow and automated mint/redeem at Reference Value, investor portal (Stellar and EVM wallets), cross-chain gateway (CCTP in and out), reconciliation & reporting | Planned |
| 3 — Mainnet | Fee engine & execution risk framework, mainnet launch with verified builds, production hardening | Planned |

## About Trakx

Trakx provides the technology for tokenized investment products: token issuance, on-chain Reference Value publication and whitelist-based investor access. Products are intended for distribution through licensed intermediaries to eligible investors. Based in Paris, backed by ConsenSys.

- Website: https://trakx.io/
- GitHub: https://github.com/trakx

## AI-assisted development

This repository uses the official Stellar skills. In Claude Code, run once per clone:

    claude plugin marketplace add stellar/stellar-dev-skill
    claude plugin install stellar-dev@stellar-dev --scope project

Approve the `stellar-docs` MCP server when asked.
