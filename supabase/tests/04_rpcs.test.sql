-- RPC behaviour: create_workspace, void_entry, replace_entry, reconcile_account,
-- report_cash_flow. docs/DATABASE.md §5–§6.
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
create function pg_temp.balance(p_name text) returns text language sql stable as $fn$
  select balance_minor from public.account_balances(pg_temp.id('ws')) where name = p_name $fn$;
create function pg_temp.expense(p_ws uuid, p_category uuid, p_account uuid, p_amount text, p_date date, p_ref uuid default gen_random_uuid())
returns jsonb language sql stable as $fn$
  select jsonb_build_object(
    'workspace_id', p_ws, 'client_ref', p_ref, 'entry_type', 'expense', 'entry_date', p_date,
    'lines', jsonb_build_array(
      jsonb_build_object('account_id', p_category, 'amount_minor', p_amount, 'currency', 'TZS'),
      jsonb_build_object('account_id', p_account, 'amount_minor', '-' || p_amount)));
$fn$;

insert into pg_temp.ctx values ('O', 'b0000000-0000-4000-8000-00000000000a');
select pg_temp.mk_user(pg_temp.id('O'), 'owner@example.test');

-- ---- create_workspace ------------------------------------------------------------
select throws_ok(
  $sql$ select public.create_workspace('No user') $sql$,
  '28000', null, 'create_workspace requires a signed-in user');

select pg_temp.login(pg_temp.id('O'));
insert into pg_temp.ctx values ('ws', public.create_workspace('Household'));

select is((select role::text from public.workspace_members where workspace_id = pg_temp.id('ws')), 'owner',
  'the creator becomes the owner');
select is((select base_currency::text from public.workspaces where id = pg_temp.id('ws')), 'TZS', 'base currency defaults to TZS');
select is((select timezone from public.workspaces where id = pg_temp.id('ws')), 'Africa/Dar_es_Salaam',
  'time zone defaults to Africa/Dar_es_Salaam');
select is((select count(*)::int from public.ledger_accounts where workspace_id = pg_temp.id('ws') and is_system), 6,
  'six system accounts are created');
select is((select count(*)::int from public.ledger_accounts where workspace_id = pg_temp.id('ws') and not is_system), 14,
  'fourteen default categories are created');
select throws_ok($sql$ select public.create_workspace('Bad', 'XYZ') $sql$, '22023', null, 'unknown currency is rejected');
select throws_ok($sql$ select public.create_workspace('Bad', 'TZS', 'Mars/Olympus') $sql$, '22023', null,
  'unknown time zone is rejected');

insert into public.ledger_accounts (workspace_id, kind, subtype, name, currency, is_spendable) values
  (pg_temp.id('ws'), 'asset', 'cash', 'Cash', 'TZS', true),
  (pg_temp.id('ws'), 'asset', 'mobile_money', 'M-Pesa', 'TZS', true),
  (pg_temp.id('ws'), 'liability', 'loan', 'Loan', 'TZS', false);

select public.post_entry(jsonb_build_object(
  'workspace_id', pg_temp.id('ws'), 'client_ref', gen_random_uuid(), 'entry_type', 'opening_balance',
  'entry_date', '2026-10-31',
  'lines', jsonb_build_array(
    jsonb_build_object('account_id', pg_temp.acct('Cash'), 'amount_minor', '10000000'),
    jsonb_build_object('account_id', pg_temp.acct('M-Pesa'), 'amount_minor', '20000000'),
    jsonb_build_object('account_id', pg_temp.acct('Loan'), 'amount_minor', '-50000000'),
    jsonb_build_object('account_id', pg_temp.acct('Opening balances'), 'amount_minor', '20000000', 'currency', 'TZS'))));

-- ---- void_entry ----------------------------------------------------------------
insert into pg_temp.ctx values ('e1', public.post_entry(
  pg_temp.expense(pg_temp.id('ws'), pg_temp.acct('Transport'), pg_temp.acct('Cash'), '200000', '2026-11-03')));
select throws_ok($sql$ select public.void_entry(pg_temp.id('e1'), '  ') $sql$, '22023', null, 'voiding requires a reason');
select lives_ok($sql$ select public.void_entry(pg_temp.id('e1'), 'wrong amount') $sql$, 'an entry can be voided');
select throws_ok($sql$ select public.void_entry(pg_temp.id('e1'), 'again') $sql$, '22023', null,
  'an entry cannot be voided twice');
select is(pg_temp.balance('Cash'), '10000000', 'a voided entry no longer affects the balance');

-- ---- replace_entry --------------------------------------------------------------
insert into pg_temp.ctx values ('e2', public.post_entry(
  pg_temp.expense(pg_temp.id('ws'), pg_temp.acct('Food & groceries'), pg_temp.acct('Cash'), '500000', '2026-11-04')));
insert into pg_temp.ctx values ('r_ref', gen_random_uuid());
insert into pg_temp.ctx values ('e2b', public.replace_entry(pg_temp.id('e2'),
  pg_temp.expense(pg_temp.id('ws'), pg_temp.acct('Food & groceries'), pg_temp.acct('Cash'), '450000', '2026-11-04', pg_temp.id('r_ref'))
  || '{"void_reason": "typo in amount"}'::jsonb));

select is((select status::text from public.journal_entries where id = pg_temp.id('e2')), 'voided', 'replace voids the original');
select is((select void_reason from public.journal_entries where id = pg_temp.id('e2')), 'typo in amount',
  'replace records the void reason');
select is((select supersedes_id from public.journal_entries where id = pg_temp.id('e2b')), pg_temp.id('e2'),
  'the replacement points to the original');
select is(pg_temp.balance('Cash'), '9550000', 'the balance reflects only the replacement');
select is(
  public.replace_entry(pg_temp.id('e2'),
    pg_temp.expense(pg_temp.id('ws'), pg_temp.acct('Food & groceries'), pg_temp.acct('Cash'), '450000', '2026-11-04', pg_temp.id('r_ref'))),
  pg_temp.id('e2b'), 'retrying a replace returns the same replacement');

-- ---- reconcile_account --------------------------------------------------------------
insert into pg_temp.ctx values ('rec_ref', gen_random_uuid());
insert into pg_temp.ctx values ('rec', public.reconcile_account(pg_temp.acct('Cash'), '10000000', '2026-11-30', pg_temp.id('rec_ref')));
select is(pg_temp.balance('Cash'), '10000000', 'reconcile brings the account to its real balance');
select is((select entry_type::text from public.journal_entries where id = pg_temp.id('rec')), 'adjustment',
  'reconcile posts an adjustment entry');
select is(
  (select amount_base_minor from public.report_income_expense(pg_temp.id('ws'), '2026-11-01', '2026-11-30')
    where account_name = 'Uncategorised income'),
  '450000', 'a surplus is recorded as uncategorised income');
select is(public.reconcile_account(pg_temp.acct('Cash'), '10000000', '2026-11-30', pg_temp.id('rec_ref')),
  pg_temp.id('rec'), 'retrying a reconcile returns the same entry');
select is(public.reconcile_account(pg_temp.acct('Cash'), '10000000', '2026-11-30', gen_random_uuid()), null::uuid,
  'nothing is posted when the balance already matches');
select is(public.reconcile_account(pg_temp.acct('Loan'), '50000000', '2026-11-30', gen_random_uuid()), null::uuid,
  'liability balances use the natural (positive) sign');
select lives_ok(
  $sql$ select public.reconcile_account(pg_temp.acct('Loan'), '48000000', '2026-11-30', gen_random_uuid()) $sql$,
  'a liability can be reconciled');
select is(pg_temp.balance('Loan'), '-48000000', 'the loan balance is updated');
select throws_ok(
  $sql$ select public.reconcile_account(pg_temp.acct('Salary'), '0', '2026-11-30', gen_random_uuid()) $sql$,
  '22023', null, 'categories cannot be reconciled');

-- ---- report_cash_flow ------------------------------------------------------------------
select public.post_entry(jsonb_build_object(
  'workspace_id', pg_temp.id('ws'), 'client_ref', gen_random_uuid(), 'entry_type', 'transfer',
  'entry_date', '2026-11-10',
  'lines', jsonb_build_array(
    jsonb_build_object('account_id', pg_temp.acct('Cash'), 'amount_minor', '3000000'),
    jsonb_build_object('account_id', pg_temp.acct('M-Pesa'), 'amount_minor', '-3000000'))));

select is(
  (select count(*)::int from public.report_cash_flow(pg_temp.id('ws'), '2026-11-01', '2026-11-30')
    where opening_minor::bigint + inflow_minor::bigint - outflow_minor::bigint <> closing_minor::bigint),
  0, 'cash flow identity holds: opening + inflow - outflow = closing');
select is(
  (select closing_minor from public.report_cash_flow(pg_temp.id('ws'), '2026-11-01', '2026-11-30') where name = 'Cash'),
  pg_temp.balance('Cash'), 'closing cash equals the account balance');
select is(
  (select (sum(inflow_minor::bigint) - sum(outflow_minor::bigint))::text
     from public.report_cash_flow(pg_temp.id('ws'), '2026-11-10', '2026-11-10')),
  '0', 'a transfer between spendable accounts nets to zero');
select is(
  (select count(*)::int from public.report_cash_flow(pg_temp.id('ws'), '2026-11-01', '2026-11-30') where name = 'Loan'),
  0, 'only spendable accounts appear in cash flow');
select throws_ok(
  $sql$ select * from public.report_cash_flow(pg_temp.id('ws'), '2026-11-30', '2026-11-01') $sql$,
  '22023', null, 'an inverted date range is rejected');

select * from finish();
rollback;
