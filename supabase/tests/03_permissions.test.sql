-- Permissions per role (docs/DATABASE.md §8, docs/SECURITY.md §4, §9).
-- Roles: O owner, A admin, M member, V viewer, X outsider (not a member).
begin;
create extension if not exists pgtap with schema extensions;
set local search_path = public, extensions;
select no_plan();

-- ---- setup -----------------------------------------------------------------
create function pg_temp.mk_user(p_id uuid, p_email text) returns void language sql as $fn$
  insert into auth.users (id, instance_id, aud, role, email, raw_app_meta_data, raw_user_meta_data, created_at, updated_at)
  values (p_id, '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', p_email, '{}', '{}', now(), now());
$fn$;
create function pg_temp.login(p_id uuid) returns void language plpgsql as $fn$
begin
  perform set_config('request.jwt.claims', json_build_object('sub', p_id, 'role', 'authenticated')::text, true);
  perform set_config('role', 'authenticated', true);
end;
$fn$;

create temp table ctx (k text primary key, id uuid) on commit drop;
grant all on pg_temp.ctx to authenticated;
create function pg_temp.id(p_k text) returns uuid language sql stable as $fn$ select id from pg_temp.ctx where k = p_k $fn$;
create function pg_temp.acct(p_name text) returns uuid language sql stable as $fn$
  select id from public.ledger_accounts where workspace_id = pg_temp.id('ws') and name = p_name $fn$;

insert into pg_temp.ctx values
  ('O', 'a0000000-0000-4000-8000-00000000000a'),
  ('A', 'a0000000-0000-4000-8000-00000000000b'),
  ('M', 'a0000000-0000-4000-8000-00000000000c'),
  ('V', 'a0000000-0000-4000-8000-00000000000d'),
  ('X', 'a0000000-0000-4000-8000-00000000000e');
select pg_temp.mk_user(pg_temp.id('O'), 'owner@example.test');
select pg_temp.mk_user(pg_temp.id('A'), 'admin@example.test');
select pg_temp.mk_user(pg_temp.id('M'), 'member@example.test');
select pg_temp.mk_user(pg_temp.id('V'), 'viewer@example.test');
select pg_temp.mk_user(pg_temp.id('X'), 'outsider@example.test');

-- Owner creates the workspace, a shared account and the roster.
select pg_temp.login(pg_temp.id('O'));
insert into pg_temp.ctx values ('ws', public.create_workspace('Family'));
insert into public.workspace_members (workspace_id, user_id, role) values
  (pg_temp.id('ws'), pg_temp.id('A'), 'admin'),
  (pg_temp.id('ws'), pg_temp.id('M'), 'member'),
  (pg_temp.id('ws'), pg_temp.id('V'), 'viewer');
insert into public.ledger_accounts (workspace_id, kind, subtype, name, currency, is_spendable)
values (pg_temp.id('ws'), 'asset', 'mobile_money', 'Family M-Pesa', 'TZS', true);
select public.post_entry(jsonb_build_object(
  'workspace_id', pg_temp.id('ws'), 'client_ref', gen_random_uuid(), 'entry_type', 'opening_balance',
  'entry_date', '2026-11-01',
  'lines', jsonb_build_array(
    jsonb_build_object('account_id', pg_temp.acct('Family M-Pesa'), 'amount_minor', '50000000'),
    jsonb_build_object('account_id', pg_temp.acct('Opening balances'), 'amount_minor', '-50000000', 'currency', 'TZS'))));
insert into pg_temp.ctx values ('owner_entry', (
  select public.post_entry(jsonb_build_object(
    'workspace_id', pg_temp.id('ws'), 'client_ref', gen_random_uuid(), 'entry_type', 'expense',
    'entry_date', '2026-11-02',
    'lines', jsonb_build_array(
      jsonb_build_object('account_id', pg_temp.acct('Utilities'), 'amount_minor', '1000000', 'currency', 'TZS'),
      jsonb_build_object('account_id', pg_temp.acct('Family M-Pesa'), 'amount_minor', '-1000000'))))));

-- ---- outsider ------------------------------------------------------------------
select pg_temp.login(pg_temp.id('X'));
select is((select count(*)::int from public.workspaces), 0, 'X: sees no workspaces');
select is((select count(*)::int from public.ledger_accounts), 0, 'X: sees no accounts');
select is((select count(*)::int from public.journal_entries), 0, 'X: sees no entries');
select is((select count(*)::int from public.postings), 0, 'X: sees no postings');
select is((select count(*)::int from public.workspace_members), 0, 'X: sees no members');
select is((select count(*)::int from public.account_balances(pg_temp.id('ws'))), 0, 'X: balances RPC returns nothing');
select is((select count(*)::int from public.report_cash_flow(pg_temp.id('ws'), '2026-11-01', '2026-11-30')), 0,
  'X: cash flow RPC returns nothing');
select is((select count(*)::int from public.profiles where id = pg_temp.id('O')), 0, 'X: cannot see the owner profile');
select throws_ok(
  $sql$ select public.post_entry(jsonb_build_object(
          'workspace_id', pg_temp.id('ws'), 'client_ref', gen_random_uuid(), 'entry_type', 'transfer',
          'entry_date', '2026-11-03', 'lines', '[]'::jsonb)) $sql$,
  '42501', null, 'X: cannot post entries');
select throws_ok(
  $sql$ insert into public.workspace_members (workspace_id, user_id, role)
        values (pg_temp.id('ws'), pg_temp.id('X'), 'owner') $sql$,
  '42501', null, 'X: cannot add themselves to a workspace');

-- ---- viewer -------------------------------------------------------------------
select pg_temp.login(pg_temp.id('V'));
select is((select count(*)::int from public.workspaces), 1, 'V: sees the workspace');
select is((select count(*)::int from public.journal_entries), 2, 'V: sees shared entries');
select throws_ok(
  $sql$ select public.post_entry(jsonb_build_object(
          'workspace_id', pg_temp.id('ws'), 'client_ref', gen_random_uuid(), 'entry_type', 'expense',
          'entry_date', '2026-11-03',
          'lines', jsonb_build_array(
            jsonb_build_object('account_id', pg_temp.acct('Food & groceries'), 'amount_minor', '100', 'currency', 'TZS'),
            jsonb_build_object('account_id', pg_temp.acct('Family M-Pesa'), 'amount_minor', '-100')))) $sql$,
  '42501', null, 'V: cannot post entries');
select throws_ok(
  $sql$ insert into public.ledger_accounts (workspace_id, kind, subtype, name, currency, visibility, holder_user_id)
        values (pg_temp.id('ws'), 'asset', 'cash', 'V wallet', 'TZS', 'private', pg_temp.id('V')) $sql$,
  '42501', null, 'V: cannot create accounts');
update public.workspaces set name = 'Renamed by viewer' where id = pg_temp.id('ws');
select is((select name from public.workspaces where id = pg_temp.id('ws')), 'Family', 'V: cannot rename the workspace');
select is((select count(*)::int from public.audit_log), 0, 'V: cannot read the audit log');

-- ---- member -------------------------------------------------------------------
select pg_temp.login(pg_temp.id('M'));
select throws_ok(
  $sql$ insert into public.ledger_accounts (workspace_id, kind, name) values (pg_temp.id('ws'), 'expense', 'New category') $sql$,
  '42501', null, 'M: cannot create categories');
select throws_ok(
  $sql$ insert into public.ledger_accounts (workspace_id, kind, subtype, name, currency, visibility, holder_user_id)
        values (pg_temp.id('ws'), 'asset', 'cash', 'Not mine', 'TZS', 'private', pg_temp.id('O')) $sql$,
  '42501', null, 'M: cannot create a private account for someone else');
select lives_ok(
  $sql$ insert into public.ledger_accounts (workspace_id, kind, subtype, name, currency, visibility, holder_user_id, is_spendable)
        values (pg_temp.id('ws'), 'asset', 'mobile_money', 'M private wallet', 'TZS', 'private', pg_temp.id('M'), true) $sql$,
  'M: can create their own private wallet');
select throws_ok(
  $sql$ insert into public.workspace_members (workspace_id, user_id, role) values (pg_temp.id('ws'), pg_temp.id('X'), 'viewer') $sql$,
  '42501', null, 'M: cannot add members');

-- Member moves shared money into their private wallet.
insert into pg_temp.ctx values ('private_transfer', (
  select public.post_entry(jsonb_build_object(
    'workspace_id', pg_temp.id('ws'), 'client_ref', gen_random_uuid(), 'entry_type', 'transfer',
    'entry_date', '2026-11-05',
    'lines', jsonb_build_array(
      jsonb_build_object('account_id', pg_temp.acct('M private wallet'), 'amount_minor', '10000000'),
      jsonb_build_object('account_id', pg_temp.acct('Family M-Pesa'), 'amount_minor', '-10000000'))))));
select ok(pg_temp.id('private_transfer') is not null, 'M: can post a transfer to their private wallet');
select throws_ok(
  $sql$ select public.void_entry(pg_temp.id('owner_entry'), 'not mine') $sql$,
  '42501', null, 'M: cannot void an entry created by someone else');

-- ---- private visibility ---------------------------------------------------------
select pg_temp.login(pg_temp.id('V'));
select is((select count(*)::int from public.ledger_accounts where name = 'M private wallet'), 0,
  'V: cannot see the member''s private account');
select is((select count(*)::int from public.journal_entries where id = pg_temp.id('private_transfer')), 0,
  'V: cannot see an entry touching a private account');
select is((select balance_minor from public.account_balances(pg_temp.id('ws')) where name = 'Family M-Pesa'), '39000000',
  'V: shared account balance is still complete');

select pg_temp.login(pg_temp.id('A'));
select is((select count(*)::int from public.ledger_accounts where name = 'M private wallet'), 1,
  'A: admins can see private accounts');
select is((select count(*)::int from public.journal_entries where id = pg_temp.id('private_transfer')), 1,
  'A: admins can see entries touching private accounts');

-- ---- admin limits and roster rules ---------------------------------------------
select throws_ok(
  $sql$ update public.workspace_members set role = 'member' where user_id = pg_temp.id('O') $sql$,
  '42501', null, 'A: cannot demote the owner');
select throws_ok(
  $sql$ delete from public.workspace_members where user_id = pg_temp.id('O') $sql$,
  '42501', null, 'A: cannot remove the owner');
select throws_ok(
  $sql$ update public.workspace_members set role = 'owner' where user_id = pg_temp.id('M') $sql$,
  '42501', null, 'A: cannot grant the owner role');
select lives_ok(
  $sql$ select public.void_entry(pg_temp.id('owner_entry'), 'duplicate') $sql$,
  'A: can void any entry');
select ok((select count(*) from public.audit_log) > 0, 'A: can read the audit log');
select lives_ok(
  $sql$ insert into public.fx_rates (workspace_id, from_currency, to_currency, rate, rate_date)
        values (pg_temp.id('ws'), 'USD', 'TZS', 2650, '2026-11-01') $sql$,
  'A: can add a workspace exchange rate');

select pg_temp.login(pg_temp.id('M'));
select throws_ok(
  $sql$ insert into public.fx_rates (workspace_id, from_currency, to_currency, rate, rate_date)
        values (pg_temp.id('ws'), 'USD', 'TZS', 2700, '2026-11-02') $sql$,
  '42501', null, 'M: cannot add exchange rates');
select is((select count(*)::int from public.profiles where id = pg_temp.id('O')), 1, 'M: can see a co-member profile');

-- ---- last owner cannot leave --------------------------------------------------
create function pg_temp.owner_leaves() returns void language plpgsql as $fn$
begin
  delete from public.workspace_members where user_id = pg_temp.id('O') and workspace_id = pg_temp.id('ws');
  set constraints all immediate;
end;
$fn$;
select pg_temp.login(pg_temp.id('O'));
select throws_ok('select pg_temp.owner_leaves()', '23514', null, 'O: the last owner cannot leave');

select * from finish();
rollback;
