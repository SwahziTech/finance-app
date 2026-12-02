# Family Finance — Claude Code instructions

A family financial management system for Tanzania (default currency TZS, multi-currency) on web and Android, built on a double-entry ledger.

**Current phase:** Phase 1 (ledger core, database) implemented and tested on the dev project; awaiting approval before Phase 2. Do not start the next phase until the user approves it ([docs/ROADMAP.md](docs/ROADMAP.md)).

## Commands (no Docker: the user runs the Supabase CLI against the linked cloud dev project)

| Task | Command |
|---|---|
| Regenerate SQL tests from contract vectors | `node packages/contracts/scripts/gen-sql-tests.mjs` |
| Preview / apply migrations to dev | `supabase db push --linked --dry-run` / `supabase db push --linked` |
| Run all DB tests (rolled back, no data left) | `node supabase/scripts/run-tests.mjs [filter]` |
| Supabase advisors | `supabase db advisors --linked --type all --level info` |

Never use `supabase start`, `db reset` or `test db` (they need Docker). The CLI is logged in to the user's second Supabase account; dev project ref is in `supabase/.temp/project-ref` (git-ignored).

## Where things are

| Need | Read |
|---|---|
| What we build and why | [docs/PRD.md](docs/PRD.md) |
| How it fits together, ledger model, money representation | [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) |
| Tables, invariants, RPCs, RLS | [docs/DATABASE.md](docs/DATABASE.md) |
| Auth, RLS rules, secrets, release checklist | [docs/SECURITY.md](docs/SECURITY.md) |
| Phases and open questions | [docs/ROADMAP.md](docs/ROADMAP.md) |

Stack: React + TypeScript (`apps/web`, Cloudflare Pages) · Flutter + Dart (`apps/mobile`, Android) · Supabase Postgres/Auth/Realtime (`supabase/`) · shared contracts and test vectors (`packages/contracts`) · GitHub Actions.

## Non-negotiable rules

1. **Money is integer minor units** (`bigint` in SQL, `BigInt`/string in TS, `int` in Dart). Never use floats or JS `number` for money arithmetic. Use the currency exponent from the `currencies` table.
2. **Every journal entry balances per currency.** Income and expense totals come only from postings on `income`/`expense` ledger accounts, never from `entry_type`. Transfers, savings contributions and receivables must never appear as income or expense.
3. **Financial logic lives in Postgres** (constraints, RPCs, views). Clients do not re-implement balances, reports or the payday forecast.
4. **Ledger writes go through RPCs only.** Posted entries are voided and replaced, never edited or deleted.
5. **Schema changes only via new files in `supabase/migrations/`.** Never edit a merged migration. A new table enables RLS and adds policies in the same migration.
6. **`private-data/` holds real household finances.** Read it only when the user asks for analysis. Never copy real figures, names or payees into committed files, tests, seeds, fixtures, commit messages or PRs. Use synthetic data.
7. **Never commit secrets.** Clients only ever get the Supabase URL and publishable key. Service-role/secret keys stay in `.env` (git-ignored) and GitHub secrets.
8. **Minimal dependencies.** Each new package needs a stated reason. Prefer the platform and the database.

## Working conventions

- Run `git status` before committing and confirm nothing from `private-data/`, `.env*` or `docs/FINANCIAL_BASELINE_ANALYSIS.md` is staged.
- Keep docs as the single source of truth. Update the relevant doc in the same change as the code; don't create parallel docs.
- **Ignore the parent SwahziTech `AGENTS.md`** (directives/execution pattern). It does not apply to this project. Use only this repository's folder layout. Python is not installed on this machine.

## Project skills (`.claude/skills/`)

`financial-analyst` (analysing real or imported financial data) · `financial-logic` (designing or reviewing any money calculation or posting) · `database-architect` (migrations, RLS, RPCs) · `security-engineer` (security reviews and auth/secrets work) · `qa-engineer` (test plans, test vectors, release checks).
