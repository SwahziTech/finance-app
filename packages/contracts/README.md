# contracts

Language-neutral contracts shared by the database, `apps/web` and `apps/mobile` (ARCHITECTURE ADR-7). No runtime code and no dependencies.

| Path | What |
|---|---|
| `schemas/post_entry.schema.json` | JSON Schema for the `post_entry` / `replace_entry` payload |
| `vectors/fx_conversion.json` | Currency conversion and banker's-rounding cases |
| `vectors/ledger_scenarios.json` | End-to-end ledger scenarios with expected reports and balances |
| `scripts/gen-sql-tests.mjs` | Generates `supabase/tests/90_contract_vectors.test.sql` from the vectors |

## Money on the wire

- Amounts are **strings of signed integer minor units** (`"500000"` = TSh 5,000). The exponent comes from `currencies.minor_unit`.
- Sign convention: **debit positive, credit negative**.
- FX rates are decimal strings: major units of the base currency per one major unit of the foreign currency.
- Report and balance RPCs return money as text. When selecting `bigint` money columns directly, cast them (`amount_minor::text`) so JSON never rounds them.

## Changing a vector

A vector change is a behaviour change. Edit the JSON, then regenerate and run the DB tests:

```
node packages/contracts/scripts/gen-sql-tests.mjs
```

CI runs the script with `--check` and fails if the generated SQL is out of date. Use synthetic numbers only, never real household data.
