# Family Finance

A family financial management system for web and Android, built for Tanzanian households: TZS by default, multiple currencies, mobile money, chamas, fixed and irregular income, and a **Money Between Paydays** forecast. Built by SwahziTech.

> **Status:** Phase 0: foundation and design. No application code yet. See [docs/ROADMAP.md](docs/ROADMAP.md).

## Stack

| Layer | Technology |
|---|---|
| Web | React + TypeScript, hosted on Cloudflare Pages |
| Mobile | Flutter + Dart (Android) |
| Database | Supabase PostgreSQL (double-entry ledger, RLS) |
| Auth / Realtime | Supabase Auth, Supabase Realtime |
| File storage | Cloudflare R2 (when needed) |
| CI/CD | GitHub Actions |

## Repository layout

```
apps/web             React + TypeScript web app
apps/mobile          Flutter Android app
packages/contracts   Shared JSON Schemas and golden test vectors
supabase/migrations  SQL migrations (the only way the schema changes)
supabase/tests       pgTAP database tests
docs/                Product and engineering documentation
.claude/skills/      Claude Code project skills
private-data/        Real financial data: local only, git-ignored
```

## Documentation

- [PRD](docs/PRD.md): what the MVP does and its acceptance criteria
- [Architecture](docs/ARCHITECTURE.md): system design, ledger model, money representation
- [Database](docs/DATABASE.md): schema, invariants, RPCs, RLS
- [Security](docs/SECURITY.md): auth, authorisation, secrets, release checklist
- [Roadmap](docs/ROADMAP.md): phases and open questions
- [CLAUDE.md](CLAUDE.md): rules for AI-assisted development

## Data and secrets policy

- `private-data/` and `docs/FINANCIAL_BASELINE_ANALYSIS.md` contain real household finances. Both are git-ignored and must never be committed or pushed.
- `.env` files are ignored. Commit only `.env.example` templates with placeholder values.
- Credentials (service-role keys, keystores, service-account JSON) never enter the repository or the client apps.
- Run `git status` before every commit and check that nothing sensitive is staged.

## Getting started

Setup instructions will be added in Phase 1, when the Supabase project is initialised.
