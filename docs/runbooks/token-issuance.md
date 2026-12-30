# Runbook: token issuance (testnet)

How the EDOT test token is created, checked, refilled and, if needed, started again. "EDO" is the strategy; `EDOT` is the asset code of its token. Signers and limits are described in [key-management.md](key-management.md).

Everything runs in Docker through `make`. The scripts are fixed to the test network.

| Variable | Values | Meaning |
|---|---|---|
| `ENVIRONMENT` | `dev` (default), `stage` | Separate accounts and contract. Stage is the public evidence |
| `RUN` | `1` (default), `2`, ... | A new number creates new keys, a new issuer and a new contract |

## Create the token

```sh
make testnet-setup ENVIRONMENT=stage
make testnet-verify ENVIRONMENT=stage
```

`testnet-setup` runs four scripts in order:

1. `01-accounts.sh` creates the keys in `.stellar/` (ignored by Git) and funds the accounts, including the three [oracle](oracle.md) keys. It also creates the `sep10` key, which is never funded.
2. `02-token.sh` sets the three issuer flags, the domain, the signers and the thresholds in one transaction, then deploys the Stellar Asset Contract. The flags come before any trustline, because clawback does not apply to trustlines opened earlier.
3. `03-distribution.sh` opens the distribution trustline with its limit, sets its signers, then authorizes it and issues 1,000 EDOT in one transaction.
4. `04-investors.sh` opens two investor trustlines, authorizes one with the compliance key, and sends 100 EDOT to each. The second payment must fail. It then writes the public addresses to the deployment file.

Every script first reads the state of the network and skips what is already done. If one stops halfway, run `testnet-setup` again.

`testnet-verify` compares the network with [`deployments/testnet-stage.json`](../../deployments/testnet-stage.json). It uses no key, so anyone can run it.

## Refill the distribution account

```sh
make testnet-refill ENVIRONMENT=stage TARGET=5000
```

`TARGET` is the balance to reach, in whole tokens, not an amount to add: running it twice does not issue twice. It needs two operational keys. The script refuses a target above 10,000 EDOT, and so does the network.

Tokens sent back to the issuer leave circulation.

## Test the rules

```sh
make testnet-test-rules
```

Runs on dev only. It checks every signature and balance rule, with the allowed case and the forbidden one. `make testnet-test-signers` sends the network every set of issuer signers, also on dev only.

## Start again with a new issuer

An asset is identified by its code **and** its issuer. The code of an existing token cannot change, and flags such as clawback do not apply to trustlines opened earlier. When the setup is wrong, the keys are lost, or Stellar resets the test network, create a new issuer with the same code:

1. Pick the next run number and create the token: `make testnet-setup ENVIRONMENT=stage RUN=2`.
2. Check it: `make testnet-verify ENVIRONMENT=stage RUN=2`. The deployment file now holds the new addresses.
3. Update the accounts, issuer and contract address in [`site/.well-known/stellar.toml`](../../site/.well-known/stellar.toml).
4. Record the new hashes in [`docs/evidence/`](../evidence/1.1-token.md).
5. Open a pull request with the three files. From then on, use the new run number in every command.

The old token still exists on the network, but the domain no longer lists it. Tokens do not move by themselves: on mainnet, every holder would need an exchange of old tokens for new ones.

After a reset of the test network, the same run number also works if `.stellar/` still has the keys. In that case, first delete the file `.stellar/log/<environment>-<run>.tsv`. The addresses stay the same and the hashes change.

## Publish `stellar.toml`

The `Pages` workflow publishes the `site/` folder when it changes on `main`. One-time setup by a repository administrator:

1. Before the first publication, in the repository settings, set the Pages source to "GitHub Actions".
2. Create the DNS record: `stage-stellar.trakx.io`, type CNAME, target `trakx.github.io`.
3. In the Pages settings, set the custom domain `stage-stellar.trakx.io` and enforce HTTPS.

Then check the published file:

```sh
curl -si https://stage-stellar.trakx.io/.well-known/stellar.toml
```

Expected: status 200, `access-control-allow-origin: *`, and content type `text/plain`. Wallets need the first two. If a header is wrong, correct it at the DNS provider with a response header rule.

GitHub Pages accepts one custom domain per repository. Where to host `stellar.trakx.io`, for mainnet, is decided in Tranche 3.
