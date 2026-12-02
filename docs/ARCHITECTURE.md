# Architecture — Family Finance

| | |
|---|---|
| Status | Draft for approval |
| Updated | 2026-12-02 |
| Related | [PRD](PRD.md) · [DATABASE](DATABASE.md) · [SECURITY](SECURITY.md) |

## 1. System overview

```
┌──────────────────────┐      ┌──────────────────────┐
│ apps/web             │      │ apps/mobile          │
│ React + TypeScript   │      │ Flutter + Dart       │
│ (Cloudflare Pages)   │      │ (Android)            │
└─────────┬────────────┘      └─────────┬────────────┘
          │  HTTPS: supabase-js / supabase_flutter  │
          │  publishable key + user JWT only        │
          ▼                                         ▼
┌──────────────────────────────────────────────────────────┐
│ Supabase                                                  │
│  Auth ── Postgres (RLS on every table) ── Realtime        │
│          ├─ tables: ledger, workspaces, budgets …         │
│          ├─ RPC functions: post_entry, void_entry, …      │
│          └─ views/functions: balances, reports, payday    │
└──────────────────────────────────────────────────────────┘
          │ (phase 2, when needed)
          ▼
   Cloudflare R2 — receipt images via short-lived signed URLs
```

**Core principle: the database is the financial engine.** All money rules (balancing, classification, balances, reports, Money Between Paydays) live in Postgres as constraints, triggers, RPC functions and views. The two clients are thin. They collect input, call RPCs and render results. This guarantees web and Android show identical numbers and keeps money logic in one tested place.

## 2. Repository layout (monorepo)

| Path | Purpose |
|---|---|
| `apps/web` | React + TypeScript SPA (Vite). Deployed to Cloudflare Pages. |
| `apps/mobile` | Flutter Android app |
| `packages/contracts` | Language-neutral contracts shared by both clients and the DB: JSON Schemas for RPC payloads, enum lists, money-formatting rules, and **golden test vectors** (JSON fixtures) for ledger and payday calculations |
| `supabase/migrations` | Ordered SQL migrations: the only way the schema changes |
| `supabase/tests` | pgTAP tests: invariants, RLS, RPCs, test vectors |
| `docs` | Product and engineering documentation |
| `.claude/skills` | Claude Code skills for this project |
| `private-data/` | Local-only real financial data. Git-ignored, never read by app code. |

No root-level JavaScript workspace tooling is added until there is more than one JS package. `apps/web` and `apps/mobile` each keep their own toolchain.

## 3. The ledger model

### 3.1 Double entry

Every financial event is a **journal entry** with two or more **postings**. Each posting moves an amount into or out of one **ledger account**.

| Ledger account kind | Examples | Normal sign |
|---|---|---|
| `asset` | Cash, M-Pesa wallet, bank, savings, chama, receivable, vehicle | Debit (+) |
| `liability` | Loan, credit, money held for others | Credit (−) |
| `income` | Salary, side income, other income (income categories) | Credit (−) |
| `expense` | Food, transport, fees (expense categories) | Debit (+) |
| `equity` | Opening balances, FX clearing, revaluation (system accounts) | Credit (−) |

**User-facing "accounts" are asset/liability ledger accounts. "Categories" are income/expense ledger accounts.** Both live in one `ledger_accounts` table, so a posting has a single, simple foreign key.

**Invariant:** for every entry and every currency, the sum of `amount_minor` is zero. A deferred constraint trigger enforces this at commit.

### 3.2 Why transfers can never be income or expense

Income and expense figures are computed **only** from postings to `income`/`expense` ledger accounts. A transfer moves value between two asset/liability accounts, so it has no posting on any income or expense account and cannot appear in those totals. This does not depend on a "type" flag or a filter someone might forget. `entry_type` exists for display and validation only. **No report sums by `entry_type`.**

| Event | Postings (TZS) | Counts as |
|---|---|---|
| Salary 1,000,000 to bank | Bank +1,000,000 / Salary (income) −1,000,000 | Income |
| Lunch 5,000 cash | Food +5,000 / Cash −5,000 | Expense |
| M-Pesa → cash 100,000, fee 2,000 | Cash +100,000 / Fees +2,000 / M-Pesa −102,000 | Fee 2,000 is expense; 100,000 is not |
| Allowance to spouse's tracked wallet | Spouse wallet +X / M-Pesa −X | Neither (internal) |
| Chama contribution | Chama +50,000 / M-Pesa −50,000 | Neither (savings) |
| Pay company cost on employer's behalf | Receivable: Employer +300,000 / Cash −300,000 | Neither (receivable) |
| Employer repays | M-Pesa +300,000 / Receivable: Employer −300,000 | Neither |
| Write off unrecovered advance | Unrecovered costs (expense) +50,000 / Receivable −50,000 | Expense |
| Loan repayment 110,000 (100k principal + 10k interest) | Loan +100,000 / Interest +10,000 / Bank −110,000 | Interest 10,000 is expense |
| Vehicle revalued down 2,000,000 | Revaluation (equity) +2,000,000 / Vehicle −2,000,000 | Neither (net worth only) |

### 3.3 Money representation

- **Storage:** `bigint amount_minor`, in the currency's ISO 4217 minor unit (TZS has exponent 2, so `TSh 1,250,000` is stored as `125000000`). The exponent comes from the `currencies` table and is never hard-coded.
- **Transport:** amounts travel as **strings of integer minor units** in JSON, and are parsed into `BigInt` (TS) and `int` (Dart, 64-bit on Android). JavaScript `number` is never used for money arithmetic.
- **Display:** formatted from minor units using the currency exponent. TZS shows no decimals by default (display only; storage keeps full precision).
- **Splits and allocation:** integer allocation with the remainder assigned deterministically (largest share first, then lowest line index), so parts always sum exactly to the whole.
- **FX:** rates stored as `numeric(28,12)`. Conversion = `round_half_even(amount_minor × rate × 10^(exp_to − exp_from))`. Each posting stores `base_amount_minor` (converted at entry time), so historical reports never change when new rates arrive.
- **Cross-currency transfers** go through the system `FX clearing` equity account, so each currency balances on its own. The implied rate is stored on the entry.

### 3.4 Immutability and corrections

Posted entries are not edited in place. An **edit** voids the original (`status = 'voided'`, reason and actor recorded) and posts a replacement linked by `supersedes_id`, in one RPC transaction. Reports exclude voided entries. Nothing is hard-deleted. Every write is captured in `audit_log` by triggers.

### 3.5 Idempotency

Every entry carries a client-generated `client_ref uuid`, unique per workspace. A retried request (common on mobile networks) returns the existing entry instead of creating a duplicate.

## 4. Data access pattern

| Operation | Mechanism |
|---|---|
| Read lists and details | Direct `select` through PostgREST; RLS filters rows |
| Create, edit or void transactions | **RPC only** (`post_entry`, `void_entry`, `replace_entry`). Direct `insert/update/delete` on `journal_entries`/`postings` is revoked from client roles. |
| Configuration (accounts, categories, budgets, goals, schedules) | Direct table writes, guarded by RLS + check constraints |
| Balances, reports, Money Between Paydays | SQL views and stable functions (`account_balances`, `report_*`, `payday_forecast`) |
| Live updates | Supabase Realtime `postgres_changes` on `journal_entries` filtered by `workspace_id`. Clients refetch affected queries on change. |

RPC functions run as `security invoker` where possible, so RLS still applies. Any `security definer` helper has a fixed `search_path` and checks membership explicitly (see SECURITY.md).

## 5. Money Between Paydays — algorithm

Implemented as `payday_forecast(workspace_id, as_of date default today_in_workspace_tz)`. It is deterministic, and its golden vectors live in `packages/contracts`.

```
next_payday     = earliest upcoming occurrence of any active schedule with is_payday = true
                  (null → runway mode)
days_left       = max(1, next_payday − as_of)                    -- in calendar days
spendable       = Σ base balances of visible accounts with is_spendable = true
committed       = Σ unposted scheduled outflows due in [as_of, next_payday)
                  (bills, chama contributions, debt installments, savings set-asides)
buffer          = workspace safety buffer (default 0)
expected_in     = Σ expected income in window with confirmed = true   (conservative default: 0)
safe_to_spend   = spendable − committed − buffer + expected_in
daily_allowance = floor(safe_to_spend / days_left)  in whole display units; 0 if negative
shortfall       = safe_to_spend < 0 → first date cumulative scheduled outflows exceed spendable

Runway mode (no payday):
avg_daily_essential = expense in categories marked essential over the last 90 days / 90
runway_days         = floor(spendable / avg_daily_essential)
```

All arithmetic is in integer minor units of the base currency. Rounding is always toward zero for allowances (never overstate what is safe).

## 6. Web app (apps/web)

- **Vite + React + TypeScript (strict).** Static build to Cloudflare Pages, no server runtime.
- Proposed minimal dependencies (confirmed at Phase 2 start): `@supabase/supabase-js`, `react-router`, `@tanstack/react-query` (cache and Realtime-driven invalidation). Charts and UI libraries are chosen only when a screen needs them.
- Types for tables and RPCs are generated with `supabase gen types typescript` and checked in.
- Config via `VITE_SUPABASE_URL` and `VITE_SUPABASE_PUBLISHABLE_KEY` only.

## 7. Android app (apps/mobile)

- Flutter stable, Android only for MVP.
- Proposed minimal dependencies: `supabase_flutter`, `flutter_secure_storage` (session storage), `intl` (formatting). State management to be decided at Phase 3 start (Riverpod proposed).
- **Online-first** with an in-memory retry queue keyed by `client_ref`. Full offline-first sync is a later phase.
- Optional app lock (device biometrics/PIN) for sensitive screens.

## 8. Environments and CI/CD (GitHub Actions)

| Environment | Database | Web | Android |
|---|---|---|---|
| Local | `supabase start` (Docker) | `vite dev` | debug build on emulator/device |
| Staging | Separate Supabase project | Cloudflare Pages preview deployments | internal test track |
| Production | Supabase production project | Cloudflare Pages production | Play Store (after beta) |

Pipelines (created in Phase 1–3, not now):

1. **PR checks:** DB migrations applied to a fresh local Supabase plus pgTAP tests; web typecheck, lint and unit tests; `flutter analyze` and `flutter test`; secret scanning.
2. **Main → staging:** `supabase db push` to staging; Pages preview deploy.
3. **Release → production:** manual approval through a GitHub Environment; migrations then web deploy; signed AAB built and uploaded as an artifact.

## 9. Key decisions

| # | Decision | Rationale |
|---|---|---|
| ADR-1 | Double-entry ledger with categories as income/expense accounts | Transfers are excluded by construction, and balances always reconcile |
| ADR-2 | `bigint` minor units with ISO exponent; strings on the wire | Exact arithmetic; no float or JS `number` precision risk |
| ADR-3 | Financial logic in Postgres, thin clients | One implementation, identical results on web and Android |
| ADR-4 | Writes to the ledger via RPC only | Atomic multi-posting writes, validation, idempotency |
| ADR-5 | Void-and-replace, never edit in place | Full audit history |
| ADR-6 | Store base-currency amount per posting at entry time | Stable historical reports |
| ADR-7 | Contracts package = JSON Schema + test vectors (no shared runtime code) | Two languages; tests keep them in step |
| ADR-8 | Online-first mobile with idempotent retries for MVP | Smaller scope; offline sync deferred, with a risk noted |
