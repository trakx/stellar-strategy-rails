# Runbook: oracle (testnet)

How the `ReferenceValueOracle` is released, deployed, checked and upgraded. The contract is described in [its README](../../contracts/reference-value-oracle/README.md), its names in [NAMING.md](../NAMING.md).

Everything runs in Docker through `make`, on the test network only. `ENVIRONMENT` and `RUN` work as in [token-issuance.md](token-issuance.md), and the token must exist first.

## Settings

| Setting | Value | Can change |
|---|---|---|
| Price format | 14 decimals, EDOT priced in Circle's testnet USDC | Never |
| Time step | 60 seconds | Never |
| Minimum interval | 10 minutes | Yes, two signatures |
| Maximum change | 20% from the last value | Yes, two signatures |
| Stale after | 26 hours | Yes, two signatures |
| History | 30 values | Yes, two signatures |
| Upgrade delay | 48 hours on stage, 24 hours on dev | Yes, two signatures |

Three separate keys sign: `oracle-admin` and `oracle-co-admin` together for governance, `oracle-publisher` for new values. None is a signer of the token accounts.

The history holds a number of values, not a period: 30 values cover 30 days with one a day, and 5 hours with one every 10 minutes.

## Release

A pushed tag such as `v0.1.0`, on a commit of `main`, starts the `Release` workflow. It runs every check, builds the contract, attests it (SEP-55) and attaches the binary to a GitHub release.

Check the signature of the attestation on the downloaded binary:

```sh
gh release download v0.1.0 --repo trakx/stellar-strategy-rails --pattern '*.wasm'
gh attestation verify reference_value_oracle.wasm --repo trakx/stellar-strategy-rails \
  --signer-workflow trakx/stellar-strategy-rails/.github/workflows/release.yml
```

### A local build can have another hash

The compiler orders the functions of the contract differently on an arm64 and on an amd64 machine. The same source, lock file and compiler then give two files of the same size with the same functions, but with different hashes. For v0.1.0:

| Built on | SHA-256 |
|---|---|
| amd64: the GitHub runners, and so the release | `fc661d7b7af8f83da5c19ebcb8252281c523b001da8e64c4bd23d58c8f1ef897` |
| arm64: an Apple Silicon Mac | `9d8d9fe348c03a0798ba2bc1047ba14a7de4f3402f3059316bd7ca5d664eb13b` |

To reproduce the hash of a release, build its tag with `make build` on an amd64 machine. On stage, only the binary of the release is deployed, so this affects dev only.

## Deploy

```sh
make testnet-oracle ENVIRONMENT=stage TAG=v0.1.0
make testnet-verify-oracle ENVIRONMENT=stage
```

The first command deploys the binary of the release, never a local build, to two contracts with the same WASM and the same settings:

- `feed` receives the real values. Nothing else is published there.
- `checks` is used only to show the rejections and the override. It holds invented prices.

They are separate because an override leaves an invented value in the contract, and the next real value would then be out of bound.

The tag, WASM hash, address, transaction and date of each deployment go to [`deployments/testnet-stage-oracle.json`](../../deployments/testnet-stage-oracle.json). Running the command twice does not deploy twice. The second command compares the network with that file. It uses no key, so anyone can run it.

On dev, `make build testnet-oracle` deploys the local build to one contract, `checks`.

## Show the rejections and the override

```sh
make testnet-oracle-checks ENVIRONMENT=stage
```

| Step | Signed by | Expected |
|---|---|---|
| Value from an account that is not the publisher | A test investor | Rejected, not authorized |
| First value, 100 | Publisher | Accepted |
| Second value inside the minimum interval | Publisher | Rejected, error 5 `SubmissionTooSoon` |
| 150 after the interval | Publisher | Rejected, error 6 `DeviationExceeded` |
| 101 after the interval | Publisher | Accepted |
| Override to 150 | Admin only | Rejected, not authorized |
| Override to 150 | Admin and co-admin | Accepted, the event says `overridden: true` |

It takes about ten minutes, because "out of bound" is only checked once the minimum interval has passed. After each rejection the script also checks that the stored value did not change.

Record the hashes in [`docs/evidence/`](../evidence/1.2-oracle.md).

The CLI does not send a call that fails its simulation. The script prepares each transaction when the call would succeed, or with a missing signature, so that the network itself rejects it and the hash has an explorer page.

## Upgrade

An upgrade needs both governance keys twice: to announce it, and to apply it after the delay. To test it on dev:

```sh
make build-upgrade testnet-oracle-upgrade    # announce
make testnet-oracle-upgrade                  # 24 hours later: apply
```

Both commands use the latest deployment. If there is a newer one by the time the delay ends, add `CONTRACT=<address>`.

## Before mainnet

- [ ] Set the maximum change and the minimum interval **together**, from the strategy's price history. With a short interval, a stolen publisher key can move the price in many small jumps: with the testnet values, 20% every 10 minutes.
- [ ] Decide who holds the governance signatures. The architecture gives them to the issuer's multisig; on testnet they are two separate keys.
- [ ] Choose the history size for the real publication frequency. The contract accepts at most 100 values.
