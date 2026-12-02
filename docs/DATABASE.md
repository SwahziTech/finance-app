# Database Design — Family Finance

| | |
|---|---|
| Status | Phase 1 implemented (`supabase/migrations/20261202170001`–`…006`); Phase 2–3 items marked |
| Updated | 2026-12-02 |
| Engine | Supabase PostgreSQL |
| Related | [ARCHITECTURE](ARCHITECTURE.md) · [SECURITY](SECURITY.md) |

This document is the design reference. The schema itself will only ever be created by files in `supabase/migrations/`.

## 1. Conventions

- Primary keys: `uuid default gen_random_uuid()`
- Every workspace-owned table has `workspace_id uuid not null` (also on `postings`, denormalised for RLS and index speed)
- Timestamps: `created_at timestamptz default now()`, `updated_at` maintained by a trigger. Business dates (`entry_date`, `due_date`) are `date` in the workspace time zone.
- Money: `*_minor bigint` plus a `currency char(3)` column, or a column that inherits the currency from its account
- Names: snake_case; enums as Postgres enum types
- **RLS is enabled on every table in `public`**, with no exceptions

## 2. Enums

```sql
member_role      : owner | admin | member | viewer
ledger_kind      : asset | liability | income | expense | equity
account_subtype  : cash | mobile_money | bank | savings | chama | receivable
                 | loan | credit | payable | property | vehicle | livestock | equipment | other
visibility       : shared | private
entry_type       : income | expense | transfer | exchange | opening_balance
                 | adjustment | debt_payment | valuation | write_off
entry_status     : posted | voided
schedule_kind    : income | bill | transfer | savings | debt_installment
frequency        : once | weekly | biweekly | monthly | yearly
budget_period    : monthly | pay_cycle
```

## 3. Tables

### 3.1 Identity and workspace

| Table | Key columns | Notes |
|---|---|---|
| `profiles` | `id` (= `auth.users.id`), `display_name`, `locale` default `'en'` | Created by trigger on sign-up |
| `workspaces` | `id`, `name`, `base_currency` → `currencies` default `'TZS'`, `timezone` default `'Africa/Dar_es_Salaam'`, `safety_buffer_minor bigint default 0`, `created_by` | |
| `workspace_members` | PK (`workspace_id`, `user_id`), `role member_role`, `joined_at` | At least one `owner` per workspace (trigger) |
| `workspace_invitations` | `id`, `workspace_id`, `email citext`, `role`, `token_hash`, `expires_at`, `accepted_at`, `invited_by` | Phase 2. Only the token hash is stored; single use; expiry ≤ 7 days. Until then, owners/admins add existing users to `workspace_members` directly. |

### 3.2 Reference

| Table | Key columns | Notes |
|---|---|---|
| `currencies` | `code char(3)` PK, `name`, `minor_unit smallint`, `symbol` | Seeded: TZS (2), USD (2), KES (2), UGX (0), EUR (2), GBP (2), … Read-only to clients. |
| `fx_rates` | `id`, `workspace_id` (nullable = global), `from_currency`, `to_currency`, `rate numeric(28,12) > 0`, `rate_date`, `source` | Unique (`workspace_id`, `from`, `to`, `rate_date`) |

### 3.3 Ledger

**`ledger_accounts`**: user accounts, categories and system accounts.

| Column | Type | Rule |
|---|---|---|
| `id`, `workspace_id` | uuid | |
| `kind` | `ledger_kind` | |
| `subtype` | `account_subtype` null | Required for `asset`/`liability`, null otherwise |
| `name` | text | Unique per (`workspace_id`, `kind`, `parent_id`, lower(name)) among non-archived rows |
| `currency` | char(3) null | **Required for asset/liability, null for income/expense/equity** (categories accept any currency) |
| `parent_id` | uuid null | Category group; same `kind` as the parent; max depth 2 |
| `holder_user_id` | uuid null | Family member who holds the account |
| `visibility` | `visibility` default `shared` | |
| `is_spendable` | bool | Counts toward Money Between Paydays (default true for cash, mobile_money, bank) |
| `is_essential` | bool | Expense categories used for runway |
| `provider` | text null | Mobile money / bank name |
| `is_system` | bool | `Opening balances`, `FX clearing`, `Revaluation`, `Uncategorised` (income and expense). Not deletable. |
| `archived_at` | timestamptz null | Archive only; never delete when postings exist |

**`journal_entries`**

| Column | Type | Rule |
|---|---|---|
| `id`, `workspace_id` | uuid | |
| `entry_type` | `entry_type` | Validated against postings shape (see §4) |
| `entry_date` | date | |
| `description`, `payee`, `notes` | text | |
| `status` | `entry_status` default `posted` | |
| `supersedes_id` | uuid null → `journal_entries` | Set on replacement entries |
| `void_reason`, `voided_by`, `voided_at` | | Required together when voided |
| `fx_rate` | numeric(28,12) null | Implied rate for `exchange`/cross-currency entries |
| `schedule_id` | uuid null → `schedules` | Phase 3: when posted from a schedule |
| `client_ref` | uuid | **Unique (`workspace_id`, `client_ref`)**: idempotency |
| `created_by`, `created_at` | | |

**`postings`**

| Column | Type | Rule |
|---|---|---|
| `id`, `entry_id`, `workspace_id` | uuid | `workspace_id` must equal the entry's (trigger) |
| `account_id` | uuid → `ledger_accounts` | Same workspace |
| `amount_minor` | bigint | `<> 0`; **debit positive, credit negative** |
| `currency` | char(3) | Must equal `account.currency` when the account has one |
| `base_amount_minor` | bigint | Converted to the workspace base currency at entry time |
| `line_no` | smallint | Order within the entry |
| `memo` | text null | Per-line note for splits |

### 3.4 Planning

| Table | Key columns | Notes |
|---|---|---|
| `schedules` | `id`, `workspace_id`, `kind schedule_kind`, `name`, `template jsonb` (validated against the `post_entry` contract), `amount_minor`, `currency`, `frequency`, `interval`, `anchor_date`, `day_of_month`, `next_due_date`, `end_date`, `is_payday bool`, `is_confirmed bool` (for expected irregular income), `auto_post bool default false`, `active bool` | Salary, bills, chama contributions, installments. Nothing posts unless confirmed or `auto_post`. |
| `budgets` | `id`, `workspace_id`, `category_id` → expense account, `period budget_period`, `amount_minor` (base currency), `starts_on`, `ends_on` null, `rollover bool` | Unique per (category, period, starts_on) |
| `savings_goals` | `id`, `workspace_id`, `name`, `target_minor`, `currency`, `target_date`, `account_id` → savings/chama account | Progress = account balance |
| `chama_details` | `account_id` PK → chama account, `group_name`, `contribution_minor`, `frequency`, `payout_expected_on`, `position` | |
| `debt_details` | `account_id` PK → liability or receivable account, `counterparty`, `direction` (`we_owe`/`owed_to_us`), `principal_minor`, `interest_rate numeric(9,6)`, `start_date`, `due_date`, `installment_minor`, `installment_frequency` | Outstanding = ledger balance |
| `asset_details` | `account_id` PK → asset account (property/vehicle/livestock/equipment), `acquired_on`, `cost_minor` | |
| `asset_valuations` | `id`, `account_id`, `valued_on`, `value_minor`, `source`, `entry_id` → the valuation entry | Each valuation posts the difference to `Revaluation` |

### 3.5 Support

| Table | Notes |
|---|---|
| `payee_memory` | (`workspace_id`, lower(payee)) → last `category_id`, `account_id`, use count. Drives suggestions. |
| `attachments` | Phase 2: `entry_id`, `r2_key`, `mime`, `size_bytes`, `uploaded_by`. Objects in a private R2 bucket. |
| `audit_log` | `id bigint identity`, `workspace_id`, `actor_id`, `action`, `table_name`, `record_id`, `before jsonb`, `after jsonb`, `at`. **Insert-only** via triggers. No update or delete grants for anyone except migrations. |

## 4. Invariants (enforced in the database)

| # | Invariant | Mechanism |
|---|---|---|
| I1 | Each entry balances per currency: `Σ amount_minor = 0` grouped by (`entry_id`, `currency`) | Deferred constraint trigger on `postings` |
| I2 | An entry has at least 2 postings | Same trigger |
| I3 | Posting currency = account currency for asset/liability accounts | Trigger |
| I4 | Posting, account and entry share a `workspace_id` | Trigger + composite FKs |
| I5 | `transfer`/`exchange` entries post only to asset/liability accounts, except optional `Fees & charges` expense lines | `post_entry` validation |
| I6 | `income` entries contain at least one income posting; `expense` at least one expense posting | `post_entry` validation |
| I7 | Voided entries are immutable; posted entries change only by void-and-replace | Revoke `update/delete` on `postings`; `journal_entries` updates only through the `void_entry` RPC |
| I8 | No archived account receives new postings | Trigger |
| I9 | At least one owner per workspace | Trigger on `workspace_members` |
| I10 | Money columns are integers; amounts ≠ 0; targets/budgets ≥ 0 | Types + check constraints |

**Reporting rule:** income and expense totals are **always** computed from postings joined to `ledger_accounts.kind in ('income','expense')`, never from `entry_type`.

## 5. Functions (RPC)

Every public RPC is a thin `security invoker` wrapper around a `private.*` `security definer` implementation (fixed `search_path`, explicit membership checks). Only `authenticated` may execute them. Money arguments and results are **text** (integer minor units).

| Function | Phase | Purpose |
|---|---|---|
| `create_workspace(name, base_currency = 'TZS', timezone = 'Africa/Dar_es_Salaam') returns uuid` | 1 ✅ | Creates the workspace, owner membership, 6 system accounts (Opening balances, FX clearing, Revaluation, Uncategorised income/expense, Fees & charges) and 14 default categories |
| `post_entry(payload jsonb) returns uuid` | 1 ✅ | Validates the payload (`packages/contracts/schemas/post_entry.schema.json`) and the entry-type shape (I5, I6), converts to base currency, and writes the entry and postings atomically. Idempotent on `client_ref`. For `exchange` entries the server adds the FX clearing lines; clients never post to FX clearing. Only `exchange` may mix currencies. |
| `void_entry(entry_id, reason)` | 1 ✅ | Marks the entry voided (reason required). Members may void entries they created; owners/admins may void any. |
| `replace_entry(entry_id, payload) returns uuid` | 1 ✅ | Void + post the replacement with `supersedes_id`, in one transaction. Optional `void_reason` in the payload. Idempotent on the new `client_ref`. |
| `reconcile_account(account_id, actual_minor text, as_of date, client_ref uuid) returns uuid` | 1 ✅ | Posts an `adjustment` against Uncategorised income (surplus) or expense (shortfall). `actual_minor` uses the natural sign: a debt of TSh 50,000 is `"5000000"`. Returns null when nothing differs. |
| `post_schedule_occurrence(schedule_id, on_date, overrides)` | 3 | Turns a due schedule item into an entry and advances `next_due_date` |
| `accept_invitation(token)` | 2 | Verifies the hashed token and adds membership |
| `delete_workspace(workspace_id)` | 2 | Owner-only deletion (PDPA). Sets `app.allow_ledger_delete` so the immutability triggers permit the cascade. |
| `payday_forecast(workspace_id, as_of)` | 3 | Money Between Paydays (see ARCHITECTURE §5) |

## 6. Balance and report functions

| Function | Phase | Returns |
|---|---|---|
| `account_balances(workspace_id)` | 1 ✅ | Per visible account: `balance_minor` (native; null for currency-neutral categories/equity) and `base_balance_minor`, posted entries only |
| `report_income_expense(workspace_id, date_from, date_to)` | 1 ✅ | Monthly totals per income/expense category in base currency, both shown positive |
| `report_cash_flow(workspace_id, date_from, date_to)` | 1 ✅ | Per spendable account: opening, inflow, outflow, closing (native and base). A transfer between spendable accounts is an outflow on one and an inflow on the other. |
| `report_net_worth(workspace_id, as_of)` | 3 | Assets, receivables, liabilities, net worth |
| `report_budget_status(workspace_id, period_start)` | 3 | Budget, spent, remaining, projected |
| `report_debts_aging(workspace_id, as_of)` | 3 | Outstanding by counterparty and age bucket |

**Visibility rule.** Account-level functions (`account_balances`, `report_cash_flow`) count **every** posted posting on accounts the caller can see. A shared account's balance therefore stays complete even when money moved to a private account the caller cannot see. Entry-level data (`journal_entries`, `postings`, `report_income_expense`) runs under RLS and excludes entries that touch an account hidden from the caller.

**Base amounts are historical.** `base_balance_minor` sums the base amounts stored at entry time. Revaluing foreign-currency balances at today's rate belongs to `report_net_worth` (Phase 3).

## 7. Indexes (initial)

- `postings (account_id, entry_id)`, `postings (workspace_id, account_id)`
- `journal_entries (workspace_id, entry_date desc) where status = 'posted'`
- `journal_entries (workspace_id, client_ref)` unique
- `schedules (workspace_id, next_due_date) where active`
- `workspace_members (user_id)`

Balance materialisation (a cached `account_balances` table maintained by trigger) is deferred until measurements show it is needed.

## 8. RLS summary

| Table group | select | insert / update / delete |
|---|---|---|
| `workspaces` | members | update: owner/admin; delete: owner |
| `workspace_members`, `workspace_invitations` | members | owner/admin (admins cannot modify owners) |
| `ledger_accounts` | members; `private` rows only to holder + owner/admin | owner/admin (members may create their own private accounts) |
| `journal_entries`, `postings` | members, excluding entries that touch a private account the user cannot see | **none directly**: via RPC only (member role or higher) |
| `schedules`, `budgets`, `savings_goals`, `*_details`, `asset_valuations` | members | owner/admin (members: schedules they created) |
| `currencies` | all authenticated users | none |
| `fx_rates` | members (+ global rows) | owner/admin for workspace rows |
| `audit_log` | owner/admin | none (trigger-written) |

Membership checks use `private.is_member(ws uuid, min_role member_role)`, a `security definer` function with `set search_path = ''`, in a schema not exposed through the API. Details are in [SECURITY.md](SECURITY.md).

## 9. Migration and test rules

- One concern per migration file, named `YYYYMMDDHHMMSS_description.sql`. Migrations are never edited after merge.
- Each migration that adds a table also enables RLS and adds its policies **in the same file**.
- `supabase/tests` contains pgTAP tests for every invariant in §4, for every RLS row in §8 (per role), and for the contract vectors. `90_contract_vectors.test.sql` is **generated** from `packages/contracts/vectors/` (`node packages/contracts/scripts/gen-sql-tests.mjs`); never edit it by hand.
- Tests run with `supabase test db --linked` against the dev project (no local Docker). Every test file runs in a transaction that rolls back. Deferred checks are forced with `set constraints all immediate`.
- Seed data (`supabase/seed.sql`) contains **only synthetic data**. Real history is imported locally with a script that reads `private-data/` and is never committed.
