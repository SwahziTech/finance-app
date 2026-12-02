-- Security posture: RLS everywhere, no anon access, no client writes to the
-- ledger, safe security-definer functions. docs/SECURITY.md §4, §9.
begin;
create extension if not exists pgtap with schema extensions;
set local search_path = public, extensions;
select no_plan();

select is(
  (select count(*)::int
     from pg_class c join pg_namespace n on n.oid = c.relnamespace
    where n.nspname = 'public' and c.relkind = 'r' and not c.relrowsecurity),
  0, 'RLS is enabled on every table in public');

select is(
  (select count(*)::int
     from pg_class c join pg_namespace n on n.oid = c.relnamespace
    where n.nspname = 'public' and c.relkind = 'r'
      and not exists (select 1 from pg_policy p where p.polrelid = c.oid)),
  0, 'every table in public has at least one policy');

select is(
  (select count(*)::int from information_schema.role_table_grants
    where grantee = 'anon' and table_schema = 'public'),
  0, 'anon has no table privileges in public');

select is(
  (select count(*)::int from information_schema.role_table_grants
    where grantee = 'authenticated' and table_schema = 'public'
      and table_name in ('journal_entries', 'postings', 'audit_log', 'currencies')
      and privilege_type in ('INSERT', 'UPDATE', 'DELETE', 'TRUNCATE')),
  0, 'authenticated cannot write ledger, audit or reference tables directly');

select is(
  (select count(*)::int
     from pg_proc p join pg_namespace n on n.oid = p.pronamespace
    where n.nspname = 'public' and p.prosecdef),
  0, 'no security definer functions are exposed in public');

select is(
  (select count(*)::int
     from pg_proc p join pg_namespace n on n.oid = p.pronamespace
    where n.nspname in ('public', 'private') and p.prosecdef
      and not exists (select 1 from unnest(coalesce(p.proconfig, '{}')) cfg where cfg like 'search_path=%')),
  0, 'every security definer function pins search_path');

select ok(not has_function_privilege('anon', 'public.post_entry(jsonb)', 'execute'),
  'anon cannot call post_entry');
select ok(not has_function_privilege('anon', 'public.create_workspace(text, text, text)', 'execute'),
  'anon cannot call create_workspace');
select ok(not has_function_privilege('anon', 'public.account_balances(uuid)', 'execute'),
  'anon cannot call account_balances');
select ok(not has_function_privilege('anon', 'public.report_income_expense(uuid, date, date)', 'execute'),
  'anon cannot call report_income_expense');
select ok(has_function_privilege('authenticated', 'public.post_entry(jsonb)', 'execute'),
  'authenticated can call post_entry');

select ok(not has_schema_privilege('anon', 'private', 'usage'), 'anon has no access to the private schema');

select ok(
  exists (select 1 from pg_publication_tables
           where pubname = 'supabase_realtime' and schemaname = 'public' and tablename = 'journal_entries')
  or not exists (select 1 from pg_publication where pubname = 'supabase_realtime'),
  'journal_entries is published to Realtime');

select * from finish();
rollback;
