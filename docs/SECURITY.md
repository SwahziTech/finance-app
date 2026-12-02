# Security — Family Finance

| | |
|---|---|
| Status | Draft for approval |
| Updated | 2026-12-02 |
| Related | [ARCHITECTURE](ARCHITECTURE.md) · [DATABASE](DATABASE.md) |

## 1. What we protect

| Asset | Sensitivity | Main threats |
|---|---|---|
| Transactions, balances, debts, net worth | High: reveals income and wealth (fraud, extortion, family conflict) | Cross-family data leaks via broken RLS; stolen phone; leaked backups |
| Member identities (names, emails, phone labels) | High (personal data under Tanzania's PDPA 2022) | Over-collection, leaks in logs |
| Auth sessions and tokens | Critical | Token theft, phishing, session reuse on shared phones |
| Service credentials (Supabase secret/service-role key, Cloudflare, Play signing key) | Critical | Committed to Git, leaked in CI logs, embedded in a client |
| Real household history in `private-data/` | Critical | Accidental commit, pasting into issues or AI prompts |

## 2. Trust boundaries

1. **Clients are untrusted.** Web and Android hold only the Supabase URL and **publishable (anon) key** plus the user's JWT. Every rule is enforced in Postgres.
2. **Postgres RLS is the authorisation layer.** UI hiding is cosmetic.
3. **Service-role / secret keys** exist only in GitHub Actions secrets and local `.env` files used for migrations or admin scripts. They are never in `apps/`.

## 3. Authentication (Supabase Auth)

- **Email + password only** (decided), with email confirmation and password reset by email. No phone/SMS sign-in, which also avoids SMS costs and SIM-swap risk.
- Minimum password length 10, with leaked-password protection enabled if the plan supports it.
- Optional TOTP MFA for owners (Supabase MFA); recommended in onboarding.
- Short JWT expiry (default 1 h) with refresh rotation. Sign out revokes the refresh token.
- Android: session stored with `flutter_secure_storage` (Android Keystore), not plain shared preferences. Optional biometric/PIN app lock after inactivity.
- Web: Supabase session in `localStorage` (default) is acceptable only together with a strict CSP (§6). Never store tokens in URLs.

## 4. Authorisation (RLS rules)

- RLS is **enabled on every table** in `public`. A CI check fails if any table lacks RLS or policies.
- Membership helper:
  ```sql
  create function private.is_member(ws uuid, min_role member_role default 'viewer')
  returns boolean language sql stable security definer set search_path = '' as $$
    select exists (
      select 1 from public.workspace_members m
      where m.workspace_id = ws and m.user_id = (select auth.uid())
        and m.role <= min_role   -- enum ordered owner < admin < member < viewer
    );
  $$;
  ```
  The `private` schema is not exposed through the API. Policies call `(select private.is_member(workspace_id, 'member'))` so the result is cached per statement.
- Ledger tables have **no client insert/update/delete grants**. Writes go through RPCs that check role and validate payloads.
- Private accounts: rows, and entries touching them, are visible only to the holder and owners/admins.
- Admins cannot change or remove owners. The last owner cannot leave or be demoted.
- Invitations: random 32-byte token, only its SHA-256 hash stored, single use, expires within 7 days, bound to the invited email.

## 5. Data protection

- **In transit:** HTTPS only (Supabase and Cloudflare default). Android `network_security_config` disallows cleartext.
- **At rest:** Supabase-managed encryption. Phone numbers and account numbers are **not collected**; only optional masked labels (e.g. `•••• 1234`).
- **Backups:** the project starts on the **Supabase Free plan** (decided), which has no point-in-time recovery and pauses inactive projects. A weekly encrypted logical export (`supabase db dump`, stored outside the repo) is therefore **required** once real family data is entered. Revisit the plan before the beta.
- **Data residency and PDPA 2022:** hosting is in **EU West (Ireland)** (ROADMAP D12). Before real data is entered, confirm whether registration with the Personal Data Protection Commission and cross-border transfer conditions apply. Provide **export my data** and **delete my account/workspace** flows.
- **Logs:** no amounts, payees or tokens in client or CI logs. Errors are reported with IDs only.
- **R2 (phase 2):** private bucket. Uploads and downloads via short-lived signed URLs issued after a membership check. Content-type and size limits.

## 6. Web hardening (Cloudflare Pages)

`_headers` file with:

- `Content-Security-Policy`: `default-src 'self'`; `connect-src` limited to the project's Supabase URL (https + wss); no `unsafe-eval`; `frame-ancestors 'none'`
- `Strict-Transport-Security`, `X-Content-Type-Options: nosniff`, `Referrer-Policy: strict-origin-when-cross-origin`, `Permissions-Policy` that disables unused features
- No third-party analytics or trackers in MVP

## 7. Secrets and repository hygiene

- `.gitignore` excludes `private-data/`, `.env*` (except `.env.example`), credential files, keystores and `docs/FINANCIAL_BASELINE_ANALYSIS.md`.
- `.env.example` files list variable **names only**.
- GitHub: secret scanning and push protection on; Dependabot for npm, pub and GitHub Actions; actions pinned to commit SHAs; `permissions:` set to least privilege per workflow; production deploys gated by a protected GitHub Environment.
- The Android upload keystore lives outside the repo. CI receives it base64-encoded from secrets and writes it to a temp path that is deleted after the build.
- AI assistants (including Claude Code) must not read `private-data/` unless explicitly asked by the user for analysis, and must never copy real figures into committed files.

## 8. Application-level controls

- Server-side validation of every RPC payload (types, amount ≠ 0, currency exists, accounts in the same workspace, date range sane).
- Idempotency via `client_ref`, so retries cannot double-post.
- Audit log of every write (actor, before/after), visible to owners/admins.
- Rate limiting: Supabase Auth built-in limits. RPC abuse is bounded per user through Postgres checks if needed.
- Dependency minimalism: each new dependency needs a stated reason in its PR.

## 9. Security test checklist (gate for each release)

- [ ] pgTAP: for each table, each role (owner, admin, member, viewer, non-member, anonymous) is tested on select/insert/update/delete as expected
- [ ] pgTAP: a non-member cannot read any row of another workspace through tables, views or RPCs
- [ ] pgTAP: private accounts and their entries are hidden from other members
- [ ] Direct insert into `postings` / `journal_entries` is rejected for `authenticated`
- [ ] `security definer` functions all have `search_path` set and live in non-exposed schemas
- [ ] Supabase advisors (security + performance lints) are clean
- [ ] No secrets in the built web bundle (grep for key patterns in CI)
- [ ] CSP headers present on the deployed site
- [ ] Android: release build has no debug logging and cleartext is disabled

## 10. Incident response (minimal)

1. Rotate the affected keys (Supabase secret keys, JWT secret if needed, Cloudflare tokens).
2. Revoke sessions (sign out all users) if tokens may be exposed.
3. Review `audit_log` and Supabase logs for the exposure window.
4. Notify affected family members. Assess PDPA notification duties.
5. Record a post-incident note in `docs/` without personal data.
