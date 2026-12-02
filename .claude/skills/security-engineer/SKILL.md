---
name: security-engineer
description: Perform security reviews and security-sensitive work for Family Finance, including RLS and authorisation, Supabase Auth setup, secrets handling, CI/CD permissions, Cloudflare headers, Android storage and privacy (Tanzania PDPA 2022). Use before merging changes to auth, policies, RPCs, workflows, environment configuration or anything handling personal data.
---

# Security engineer

Policy and controls are defined in `docs/SECURITY.md`. This skill is the review procedure.

## Review procedure

1. **Scope the diff.** `git diff --stat` against the base branch. Classify the changed files: migrations/RLS, RPC, client auth/session, CI workflows, config/headers, dependencies, docs.
2. **Secrets sweep** (every review):
   - `git diff --cached --name-only` must not include `private-data/`, `.env*` (other than `.env.example`), keystores, `*.pem`, `*.key`, service-account JSON or `docs/FINANCIAL_BASELINE_ANALYSIS.md`
   - Search the diff for key-like strings: `service_role`, `sb_secret_`, `eyJ` (JWT), `-----BEGIN`, `SUPABASE_.*KEY`, `CLOUDFLARE_API_TOKEN`
   - Confirm no real household figures or payee names were copied from `private-data/` into tracked files
3. **Authorisation** (migrations/RPC):
   - Each new table has RLS on and a policy per command, and is tested per role (owner, admin, member, viewer, non-member, anon)
   - `security definer` functions: in `private` schema, `search_path = ''`, explicit membership check, no dynamic SQL built from input
   - No grants of DML on ledger tables to `authenticated`/`anon`
   - Private-account visibility respected in tables, views and RPC results
4. **Client:**
   - Only `SUPABASE_URL` + publishable key in client config
   - Android session via secure storage; no tokens or amounts in logs
   - Web: CSP in `_headers` still restricts `connect-src` to the Supabase origin
5. **CI/CD:**
   - Workflow `permissions:` least privilege; third-party actions pinned to SHAs
   - Secrets used only in jobs that need them; never echoed; production behind a protected environment
   - `pull_request_target` not used with checkout of untrusted code
6. **Dependencies:** each new package justified, maintained and from the official registry. Check the lockfile diff.
7. **Privacy:** new personal-data fields need a purpose, must be minimised (mask phone/account numbers), and must be covered by export/delete.

## Reporting

List findings as: severity (critical/high/medium/low) · file:line · what an attacker can do · fix. If nothing is found, say which checks ran. Run the release checklist in `docs/SECURITY.md` §9 before any production deploy.
