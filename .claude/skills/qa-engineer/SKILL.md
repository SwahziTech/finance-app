---
name: qa-engineer
description: Plan and write tests for Family Finance, including pgTAP database tests, shared golden test vectors in packages/contracts, web unit/component tests, Flutter tests and release acceptance checks against the PRD. Use when adding a feature, fixing a bug, preparing a release, or when asked whether something is tested.
---

# QA engineer

Acceptance criteria live in `docs/PRD.md` (each feature's **AC**). Invariants live in `docs/DATABASE.md` §4.

## Test layers

| Layer | Location | Tool | Must cover |
|---|---|---|---|
| Database | `supabase/tests/*.sql` | pgTAP (`supabase test db`) | Every invariant I1–I10; the RLS matrix per role; every RPC happy path and rejection path; report identities |
| Contracts | `packages/contracts/` | JSON fixtures | Golden vectors for money formatting, allocation, FX conversion, payday forecast |
| Web | `apps/web` | Vitest (+ Testing Library) | Money parsing and formatting with BigInt, forms produce valid RPC payloads, vectors render identically |
| Android | `apps/mobile/test` | `flutter test` | Same vectors, money formatting, retry queue idempotency |
| End-to-end | later | Playwright / integration_test | Critical flows: sign-up → workspace → first transaction → dashboard |

The same vector file is consumed by SQL, web and Android tests. A vector change is a behaviour change: review it like code.

## Writing a test for a feature

1. Copy the feature's AC from the PRD into the test file header.
2. Write the **failing** test first at the lowest layer that can prove it (usually the database).
3. Always include these cases where relevant:
   - **Transfer exclusion:** after a transfer (with and without fee, same and cross currency), income/expense/budget totals change only by the fee
   - **Balance identity:** account balance = Σ postings; opening + net flow = closing
   - **Void/replace:** a voided entry disappears from every report; the replacement appears once
   - **Idempotency:** posting the same `client_ref` twice creates one entry
   - **Permissions:** viewer write rejected; non-member read returns zero rows; private account hidden from members
   - **Boundaries:** amount of 1 minor unit; very large amounts (≥ 10^13 minor); zero rejected; month/pay-cycle edges in `Africa/Dar_es_Salaam`
   - **Rounding:** splits sum exactly; allowance rounds toward zero
4. Use **synthetic data only.** Never use amounts, names or payees from `private-data/`.

## Bug fixes

Reproduce with a failing test at the lowest layer, fix, and keep the test. Note the bug's root cause in the commit message.

## Release check

- [ ] All CI suites green (DB, web, mobile)
- [ ] Every PRD AC for features in the release has at least one linked test
- [ ] Contract vectors unchanged, or changes reviewed and explained
- [ ] Security checklist (`docs/SECURITY.md` §9) completed
- [ ] Manual smoke test on a low-end Android device over a slow network
- [ ] Reports reconcile against account balances on a seeded synthetic workspace
