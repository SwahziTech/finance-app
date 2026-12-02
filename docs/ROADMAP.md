# Roadmap — Family Finance

| | |
|---|---|
| Status | Draft for approval |
| Updated | 2026-12-02 |
| Related | [PRD](PRD.md) · [ARCHITECTURE](ARCHITECTURE.md) |

Phases are sequential gates. A phase is "done" only when its exit criteria pass in CI.

## Phase 0 — Foundation ✅ (awaiting approval)

- Git repository, monorepo folders, `.gitignore`
- Financial baseline analysis (local only)
- PRD, architecture, database, security and roadmap docs
- `CLAUDE.md` and project skills

**Exit:** user approves the documents. Product decisions are recorded in §4.

## Phase 1 — Ledger core (database) ✅ (awaiting approval)

Done 2026-12-02: 7 migrations applied to the dev project (EU West). 242 pgTAP assertions pass (security posture, invariants, permissions per role, RPCs, 143 generated contract-vector checks), and the Supabase advisors report no security findings. Tests run via `supabase db query` (no Docker); CI runs the same runner against dev once its secrets are added.

- `supabase init`, local stack; migrations for workspace, members, currencies, ledger accounts, journal entries, postings, audit log
- RPCs: `create_workspace`, `post_entry`, `void_entry`, `replace_entry`, `reconcile_account`
- Views: `account_balances`, `report_income_expense`, `report_cash_flow`
- `packages/contracts`: JSON Schema for `post_entry`, money-formatting rules, ledger test vectors
- pgTAP: all invariants I1–I10, RLS matrix per role, transfer-exclusion tests
- GitHub Actions: migrations + pgTAP on every PR

**Exit:** all DB tests green; a transfer, split, fee, FX transfer and void/replace each proven by tests.

## Phase 2 — Web MVP (React + TS)

- Vite app scaffold, auth, workspace switcher and invitations
- Accounts (incl. mobile money), transactions (income, expense, split, transfer, fee), categories
- Dashboard (without forecast), reports v1, CSV export
- Realtime refresh
- Cloudflare Pages preview + production deploy with security headers

**Exit:** a family can run a full month in the web app; reports reconcile with account balances.

## Phase 3 — Planning features (DB + web)

- Schedules (salary, bills, chama), `post_schedule_occurrence`
- **Money Between Paydays** (`payday_forecast`) with contract test vectors, including runway mode
- Budgets (monthly and pay-cycle), savings goals, chama details
- Debts and receivables (incl. write-off), assets and valuations, net worth report

**Exit:** test vectors pass in SQL and web; the forecast matches manual calculation for 3 real-shaped scenarios.

## Phase 4 — Android MVP (Flutter)

- Auth with secure session storage, app lock
- Quick-add (repeat transaction in 4 taps or fewer), transfers, accounts, dashboard with forecast, budgets
- Idempotent retry queue
- Internal test track build via GitHub Actions

**Exit:** the same test vectors pass in `flutter test`; field test on a low-end Android device over 3G.

## Phase 5 — Historical import and beta

- Local-only import script: reads `private-data/`, maps the baseline groups to categories and receivables, and posts via RPC to the family workspace (script committed, data never)
- Opening balances and first reconciliation
- 4-week family beta; fix and measure against PRD success metrics

## Later (post-MVP candidates)

Offline-first sync on Android · receipt photos on R2 · Swahili UI translation · SMS/statement import (subject to Play policy) · iOS · reminders and push notifications · shared family goals.

## 4. Decisions (2026-12-02)

| # | Topic | Decision |
|---|---|---|
| D1 | Spouse allowance | Transfer to her own tracked wallet account (shared visibility). Her spending is recorded as expenses. |
| D2 | First workspace members | Primary earner = **owner**; spouse joins as **member** |
| D3 | Company / employer advances | Tracked as a **receivable** account in the family workspace; repayments are transfers back |
| D4 | Supabase plan | **Free** plan to start; weekly logical backup required once real data is entered (SECURITY §5) |
| D5 | Baseline analysis | `docs/FINANCIAL_BASELINE_ANALYSIS.md` stays **git-ignored** |
| D6 | Platform order | Database → **web first** → Android |
| D7 | Sign-in | **Email + password only** |
| D8 | Farm / poultry | No separate tracking: recorded under the **Other** expense category |
| D9 | Language | **English** at launch, strings externalised for later Swahili |
| D10 | Currencies | **TZS only** for now; multi-currency stays in the design |
| D11 | Parent `AGENTS.md` | **Does not apply** to this project; follow this repository's layout only |
| D12 | Supabase region | **EU West (Ireland, `eu-west-1`)**: the dev project was created there and kept (originally planned as Frankfurt; both are EU/GDPR). Check PDPA 2022 cross-border transfer conditions before real data is entered. |

## 5. Open questions

None blocking. Product and platform decisions are complete.

**Baseline data questions** (affect the Phase 5 import, not the design): see §8 of the local baseline analysis: unstated diesel, unflagged work items, company repayments, the possible Oct 4 duplicate, other income sources, crash recovery, payday date, missing chama contributions, current balances, any existing loans.
