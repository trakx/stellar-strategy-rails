# Naming

[`ARCHITECTURE.md`](ARCHITECTURE.md) is the approved specification and keeps its original wording. The code and the other documents use the current names below. Only names changed: the behaviour is the one specified.

| Approved name | Current name |
|---|---|
| NAV | Reference Value |
| `NAVOracle`, `NavOracle` | `ReferenceValueOracle` |
| `contracts/nav-oracle` | [`contracts/reference-value-oracle`](../contracts/reference-value-oracle) |
| `submit_nav` | `submit_reference_value` |
| `submit_nav_override` | `submit_reference_value_override` |
| `latest_nav` | `latest_reference_value` |
| `nav_age` | `reference_value_age` |
| `NavRecord` | `ReferenceValueRecord` |
| `NavUpdated` | `ReferenceValueUpdated` |

The SEP-40 names (`price`, `prices`, `lastprice`, `base`, `assets`, `decimals`, `resolution`) and the `price` field are unchanged.

`make check-names` reads the public names from the built contract and fails if "nav" is one of the words. CI runs it on every pull request.
