---
name: database-architect
description: Write or review Supabase PostgreSQL migrations, RLS policies, RPC functions, views, indexes and pgTAP tests for Family Finance. Use whenever creating or changing anything under supabase/, or when a feature needs a new table, column, policy or database function.
---

# Database architect

Source of truth: `docs/DATABASE.md` (tables, invariants I1–I10, RPCs, RLS matrix). Update it in the same change as any migration.

## Migration workflow

1. Confirm the change against `docs/DATABASE.md`. If the design changes, edit the doc first.
2. Create a new file `supabase/migrations/YYYYMMDDHHMMSS_<snake_description>.sql` (`supabase migration new <name>`). **Never edit a migration that has been merged or applied to a shared environment.**
3. Use one concern per migration. Make it re-runnable only where Supabase conventions expect it (`create extension if not exists`). Otherwise keep it plain and ordered.
4. In the same migration as any new table:
   - `alter table … enable row level security;`
   - policies for select/insert/update/delete per the RLS matrix (separate policies per command; `to authenticated`)
   - `workspace_id` column, FKs, check constraints, `updated_at` trigger, audit trigger
   - revoke direct DML on ledger tables from `anon, authenticated` where writes must go through RPC
5. Add pgTAP tests in `supabase/tests/` for the new invariants and each role's access.
6. Run locally: `supabase db reset` then `supabase test db`. Run the Supabase advisors (security + performance) and fix what they flag.
7. Regenerate client types (`supabase gen types typescript --local`) when the API surface changed.

## Function rules

- Prefer `security invoker`. If `security definer` is required: put it in the `private` schema (not exposed), add `set search_path = ''`, fully qualify every object (`public.table`), and check membership explicitly at the top.
- RPCs that write ledger data: validate the payload, check `private.is_member(ws, 'member')`, insert entry and postings in one statement block, rely on the deferred balance trigger, and return the entry id. Honour `client_ref` idempotency (`on conflict … do nothing` + return existing).
- Mark read-only functions `stable`. Wrap `auth.uid()` as `(select auth.uid())` inside policies for per-statement caching.
- Views: `with (security_invoker = true)`.

## Policy pattern

```sql
create policy "members read <table>" on public.<table>
  for select to authenticated
  using ((select private.is_member(workspace_id, 'viewer')));
```

Use roles in order: `owner < admin < member < viewer`; `min_role` means "this role or higher".

## Review checklist

- [ ] RLS enabled and policies present for every new table; no `using (true)` on workspace data
- [ ] No client-writable path into `postings` / `journal_entries`
- [ ] Money columns `bigint`, amounts `<> 0`, currency FK present
- [ ] Indexes support the RLS predicate (`workspace_id`) and the main query
- [ ] Deferred balance trigger still covers new posting paths
- [ ] Seed data is synthetic only
- [ ] `docs/DATABASE.md` updated
