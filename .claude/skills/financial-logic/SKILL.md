---
name: financial-logic
description: Design, implement or review any money calculation or ledger posting in Family Finance, including entry shapes, splits, fees, FX conversion, rounding, balances, budgets, reports and the Money Between Paydays forecast. Use before writing or changing code that touches amounts, postings, reports or payday logic, in SQL, TypeScript or Dart.
---

# Financial logic

The ledger model, sign convention and payday algorithm are defined in `docs/ARCHITECTURE.md` §3 and §5. This skill is the working checklist for applying them.

## Before writing any posting logic

Write the posting table first, then the code:

| account (kind) | currency | amount_minor | base_amount_minor |
|---|---|---|---|

Check that:
- [ ] Σ `amount_minor` = 0 for **each currency** in the entry
- [ ] Debit positive, credit negative (asset/expense up = +; income/liability/equity up = −)
- [ ] Transfers touch only asset/liability accounts, plus an optional `Fees & charges` expense line
- [ ] Cross-currency movement routes through `FX clearing` (equity), so each currency balances separately
- [ ] Fees, interest and write-offs are explicit expense lines; principal never is
- [ ] Valuation changes post to `Revaluation` (equity), never to income/expense

## Arithmetic rules

- Integers in minor units only. Exponent from `currencies.minor_unit`.
- **SQL:** `bigint`; conversions in `numeric` then `round()` with half-even via an explicit helper; cast back to `bigint`.
- **TypeScript:** parse wire strings to `BigInt`; never `Number()`, `parseFloat`, or `toFixed` on money. Format only at the edge.
- **Dart:** `int` (64-bit on Android); never `double` for money.
- **Allocation (splits, budget shares):** distribute `floor(total × weight / Σweights)`, then give the remainder one minor unit at a time by largest fractional part, ties to lowest line index. Parts must sum exactly to the total.
- **Allowances and "safe to spend":** round toward zero. Never overstate available money.
- **FX:** use the rate stored on the entry or posting; historical reports never re-convert with today's rate.

## Report rules

- Income/expense = postings joined to `ledger_accounts.kind in ('income','expense')`, `status = 'posted'`. **Never filter or sum by `entry_type`.**
- Exclude voided entries everywhere. Include split lines individually.
- Period boundaries use `entry_date` in the workspace time zone (`Africa/Dar_es_Salaam`). Pay-cycle periods run from payday (inclusive) to next payday (exclusive).
- Cash-flow identity must hold: opening + inflow − outflow = closing, for spendable accounts.

## Money Between Paydays changes

1. Update the algorithm in `docs/ARCHITECTURE.md` §5 first.
2. Add or adjust golden vectors in `packages/contracts` (input state → expected outputs in minor units). Cover: normal cycle; commitments larger than balance (shortfall date); payday today; no payday (runway mode); unconfirmed irregular income ignored; multi-currency balances; private accounts hidden from a member.
3. Make the SQL function pass the vectors, then the clients that display them.

## Red flags in review

`float`, `double`, `real`, `Number(`, `parseFloat`, `/ 100` on money, `Math.round` on money, summing by `entry_type`, client-side balance computation, editing a posted entry in place, a migration that changes how historical amounts are computed.
