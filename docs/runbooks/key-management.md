# Runbook: key management (testnet)

Who can sign what on the two accounts that control the EDOT test token, which risks were accepted, and what must change before mainnet.

> **Mandatory review before mainnet.** The weights, thresholds, cap and key storage below are approved for testnet only.

## Issuer account

| Key | Weight |
|---|---|
| `operational-1`, `operational-2`, `operational-3` | 6 each |
| `cold-1`, `cold-2` | 10 each |
| `compliance` | 1 |
| Original account key | 0 (disabled) |

Stellar assigns each operation to a threshold. The assignment cannot be changed:

| Threshold | Value | Operations |
|---|---|---|
| Low | 1 | Authorize or freeze a classic account, change the flags of its trustline, raise the issuer's sequence number, claim a claimable balance, extend or restore contract data |
| Medium | 12 | Issue, claw back, change flags or domain, and every contract administration call: authorize a contract account, mint, change the administrator |
| High | 20 | Change signers or thresholds |

- Authorizing or freezing a classic account takes one key. The compliance service holds the `compliance` key and does it on every approval and revocation. **Use one signature only:** the network rejects a transaction with a signature left over once the threshold is met (`TxBadAuthExtra`).
- Issuing, clawing back and contract administration take two operational or cold keys.
- The three operational keys together reach 18, so changing signers always needs at least one cold key.
- One cold key and two operational keys reach 22, so the account survives the loss of one cold key.
- The compliance key never helps another key reach the medium or high threshold: every other weight is even, and so are both thresholds.

`make check-signers` checks these rules for all 64 sets of the six keys, and runs in CI. `make testnet-test-signers` sends all of them to the network, on dev.

### Add the compliance signer to an existing issuer

New issuers get these weights from the start. For an issuer with the former ones (3, 5 and thresholds 6, 6, 10):

```sh
make testnet-accounts ENVIRONMENT=stage            # creates the missing keys
make testnet-compliance-signer ENVIRONMENT=stage   # one transaction, both cold keys
make testnet-compliance-checks ENVIRONMENT=stage   # what the new key can and cannot do
```

It cannot lock the issuer:

- The network checks the signatures against the setup before the transaction, then applies all of it or nothing.
- The script starts only from the exact former setup. Before signing, it compares the whole transaction with the six signers and three thresholds above, and stops at any difference.
- Weights come before thresholds, so the two cold keys can change the signers at every point of the list as well.

### Accepted risks

**Any single operational, cold or compliance key can authorize or freeze an account.** With the former weights it took two keys. No choice of weights gives this right to the compliance key alone. A stolen key could:

- authorize an account that no one approved, or freeze any classic account, the distribution account included;
- remove the clawback right from an existing trustline, which cannot be undone;
- use the issuer as the source of its own transactions: spend its XLM on fees, or raise its sequence number so far that the issuer can no longer be a source.

It cannot issue, claw back, change signers or thresholds, or authorize a contract account. To limit the damage, the compliance service sends its transactions from the account of its own key, never from the issuer.

**Two operational keys can change the issuer flags and the contract administrator.** Both are medium-threshold actions on Stellar, the same level as issuing, so they cannot be reserved for the cold keys without also requiring a cold key for every issuance. The architecture document places flags under the high threshold; the protocol does not allow that.

- `AUTH_IMMUTABLE` is irreversible: once set, no flag can change again.
- A transferred contract administrator can mint through the contract until the new administrator gives the role back.

Before mainnet: review this scheme, and add an alert on every flag or administrator change.

## Distribution account

| Key | Weight |
|---|---|
| `payment` | 3 |
| `operational-1`, `operational-2`, `operational-3` | 2 each |
| Original account key | 0 (disabled) |

| Threshold | Value | Who reaches it |
|---|---|---|
| Low, medium: payments and trustline | 3 | The payment key, or two operational keys |
| High: signers and thresholds | 4 | Any two of the four keys |

### Accepted risk

**The payment key alone can move the whole balance of this account.** Stellar does not separate payments by amount. The loss is bounded:

- The balance is capped.
- The token can only go to authorized accounts, and two operational keys can claw it back. **This no longer holds if the compliance key is stolen too:** the thief could authorize their own account and remove the clawback right from its trustline.
- More tokens need two signatures on the issuer.

### Balance cap: 10,000 EDOT

This is a round test figure, unrelated to any real volume. It is enforced twice: `refill.sh` refuses a higher target, and the trustline limit makes the network reject the payment.

The trustline limit protects against mistakes. The payment key can raise it alone, but gains no token by doing so.

- **Future alert:** warn when the balance goes above the cap, or when the trustline limit changes.
- **Tranche 2:** review the limit before redemptions start. Redeemed tokens return to this account; at the limit they are rejected and the redemption is blocked.
- **Before mainnet:** set the cap from the expected volume.

## Oracle keys

`oracle-admin`, `oracle-co-admin` and `oracle-publisher` are three separate accounts, not signers of the token accounts. The contract refuses the same address in two roles.

| Key | Can do |
|---|---|
| `oracle-publisher` | Publish a value inside the limits |
| `oracle-admin` with `oracle-co-admin` | Settings, override, upgrade, and replacing any of the three keys. A new governance key must sign too |

Neither governance key acts alone, so losing one of them blocks governance. On testnet, deploy the oracle again, as described in [oracle.md](oracle.md).

## Compliance service keys

| Key | Can do |
|---|---|
| `compliance` | Authorize or freeze a classic account, as described above. Its account is funded and pays the fees |
| `sep10` | Sign the login challenges that prove who owns a wallet (SEP-10). It has no role on any account and no funds |

Contract accounts are authorized with `set_authorized`, on the asset contract. The issuer administers it and a contract call needs the medium threshold, so this takes two operational keys. `make testnet-compliance-checks` shows both.

## Key storage

On testnet, every key is a file in `.stellar/` on the machine that ran the scripts, readable by its user only and ignored by Git. **The "cold" keys are cold in name only.** This tests the weights, not the custody.

Never commit, print or send a key, and never reuse a testnet key on mainnet. Mainnet keys are created separately, and where each one is kept is part of the review.

## Replace a key

| Lost or stolen | Replaced by |
|---|---|
| One operational key, issuer | One cold key with the two other operational keys, or both cold keys |
| One cold key | The other cold key with two operational keys |
| Compliance key | Both cold keys, or one cold key with two operational keys |
| Payment key | Two operational keys |
| One operational key, distribution | Any two of the other keys |

A replacement is one transaction with two `set-options` operations: add the new signer with the same weight, and set the old one to weight 0. An operational key is a signer of both accounts, so replace it in both. If a key was stolen, first claw back or freeze as needed. If it was the compliance key, replace it first, then review every authorization since the theft.

**While a stolen compliance key is still a signer, do not use the issuer as transaction source.** The thief can raise its sequence number, once to the maximum or again and again, and block every transaction that uses it. Send the replacement from another funded account, with the issuer as the source of the operations only. Transactions already use that form in `compliance-checks.sh`.

The `sep10` key signs for no account: replace it in the compliance service and in `stellar.toml`.

If the remaining keys cannot reach the high threshold, the signers can no longer change. On testnet, start again with a new issuer, as described in [token-issuance.md](token-issuance.md).

## Review before mainnet

- [ ] Issuer weights and thresholds, and the accepted risks on single-key authorization, flags and contract administrator
- [ ] Distribution weights and thresholds, and the accepted risk on the payment key
- [ ] Balance cap and trustline limit
- [ ] Alerts: balance above the cap, limit changes, flag changes, administrator changes, authorizations that the compliance service did not send
- [ ] Oracle governance: the architecture gives both signatures to the issuer's multisig, while testnet uses two separate keys
- [ ] Oracle maximum change and minimum interval, set together: see [oracle.md](oracle.md)
- [ ] Where each key is kept, and by whom
