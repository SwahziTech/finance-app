-- Ledger invariants I1–I4, I7, I8 (docs/DATABASE.md §4).
-- Deferred checks are forced with SET CONSTRAINTS ALL IMMEDIATE because the
-- test transaction is rolled back and never commits.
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

select pg_temp.mk_user('11111111-1111-4111-8111-111111111111', 'owner@example.test');
select pg_temp.login('11111111-1111-4111-8111-111111111111');

insert into pg_temp.ctx values ('ws', public.create_workspace('Invariants'));

insert into public.ledger_accounts (workspace_id, kind, subtype, name, currency, is_spendable)
select id, 'asset', 'cash', 'Cash', 'TZS', true from pg_temp.ctx where k = 'ws';
insert into public.ledger_accounts (workspace_id, kind, subtype, name, currency, is_spendable)
select id, 'asset', 'cash', 'Old wallet', 'TZS', true from pg_temp.ctx where k = 'ws';

create function pg_temp.ws() returns uuid language sql stable as $fn$ select id from pg_temp.ctx where k = 'ws' $fn$;
create function pg_temp.acct(p_name text) returns uuid language sql stable as $fn$
  select id from public.ledger_accounts where workspace_id = pg_temp.ws() and name = p_name $fn$;

-- A valid expense through the RPC.
insert into pg_temp.ctx values ('e1', public.post_entry(jsonb_build_object(
  'workspace_id', pg_temp.ws(), 'client_ref', gen_random_uuid(), 'entry_type', 'expense',
  'entry_date', '2026-11-02',
  'lines', jsonb_build_array(
    jsonb_build_object('account_id', pg_temp.acct('Food & groceries'), 'amount_minor', '500000', 'currency', 'TZS'),
    jsonb_build_object('account_id', pg_temp.acct('Cash'), 'amount_minor', '-500000')))));

select lives_ok('set constraints all immediate', 'a valid RPC entry passes the deferred balance check');
set constraints all deferred;

-- ---- I7: clients cannot write the ledger directly --------------------------
select throws_ok(
  $sql$ insert into public.journal_entries (workspace_id, entry_type, entry_date, client_ref)
        values (pg_temp.ws(), 'expense', '2026-11-02', gen_random_uuid()) $sql$,
  '42501', null, 'authenticated cannot insert journal entries directly');

select throws_ok(
  $sql$ insert into public.postings (entry_id, workspace_id, account_id, amount_minor, currency, base_amount_minor, line_no)
        values ((select id from pg_temp.ctx where k = 'e1'), pg_temp.ws(), pg_temp.acct('Cash'), 1, 'TZS', 1, 9) $sql$,
  '42501', null, 'authenticated cannot insert postings directly');

select throws_ok(
  $sql$ update public.journal_entries set description = 'edited' where id = (select id from pg_temp.ctx where k = 'e1') $sql$,
  '42501', null, 'authenticated cannot update journal entries directly');

-- ---- account rules -----------------------------------------------------------
select throws_ok(
  $sql$ delete from public.ledger_accounts where id = pg_temp.acct('Fees & charges') $sql$,
  '23514', null, 'system accounts cannot be deleted');

select throws_ok(
  $sql$ update public.ledger_accounts set archived_at = now() where id = pg_temp.acct('Opening balances') $sql$,
  '23514', null, 'system accounts cannot be archived');

select throws_ok(
  $sql$ delete from public.ledger_accounts where id = pg_temp.acct('Cash') $sql$,
  '23503', null, 'an account with postings cannot be deleted');

select throws_ok(
  $sql$ insert into public.ledger_accounts (workspace_id, kind, name, currency)
        values (pg_temp.ws(), 'expense', 'Bad category', 'TZS') $sql$,
  '23514', null, 'categories cannot have a currency');

update public.ledger_accounts set archived_at = now() where id = pg_temp.acct('Old wallet');
select throws_ok(
  $sql$ select public.post_entry(jsonb_build_object(
          'workspace_id', pg_temp.ws(), 'client_ref', gen_random_uuid(), 'entry_type', 'transfer',
          'entry_date', '2026-11-03',
          'lines', jsonb_build_array(
            jsonb_build_object('account_id', pg_temp.acct('Old wallet'), 'amount_minor', '100'),
            jsonb_build_object('account_id', pg_temp.acct('Cash'), 'amount_minor', '-100')))) $sql$,
  '22023', null, 'I8: posting to an archived account is rejected');

-- ---- privileged-path invariants (as the table owner) ---------------------------
reset role;

create function pg_temp.post_raw(p_lines jsonb) returns void language plpgsql as $fn$
declare
  e uuid;
  l jsonb;
  n int := 0;
begin
  set constraints all deferred;
  insert into public.journal_entries (workspace_id, entry_type, entry_date, client_ref)
  values (pg_temp.ws(), 'expense', '2026-11-04', gen_random_uuid())
  returning id into e;
  for l in select value from jsonb_array_elements(p_lines) loop
    n := n + 1;
    insert into public.postings (entry_id, workspace_id, account_id, amount_minor, currency, base_amount_minor, line_no)
    values (e, pg_temp.ws(), pg_temp.acct(l ->> 'account'), (l ->> 'amount')::bigint,
            coalesce(l ->> 'currency', 'TZS'), (l ->> 'amount')::bigint, n);
  end loop;
  set constraints all immediate;
end;
$fn$;

select throws_ok(
  $sql$ select pg_temp.post_raw('[{"account":"Food & groceries","amount":"100"},{"account":"Cash","amount":"-90"}]') $sql$,
  '23514', null, 'I1: an unbalanced entry is rejected at commit');

select throws_ok(
  $sql$ select pg_temp.post_raw('[{"account":"Cash","amount":"100"}]') $sql$,
  '23514', null, 'I2: an entry needs at least two postings');

select throws_ok(
  $sql$ select pg_temp.post_raw('[{"account":"Food & groceries","amount":"100","currency":"USD"},{"account":"Cash","amount":"-100","currency":"USD"}]') $sql$,
  '23514', null, 'I3: posting currency must match the account currency');

select throws_ok(
  $sql$ update public.postings set amount_minor = 999 where entry_id = (select id from pg_temp.ctx where k = 'e1') $sql$,
  '23514', null, 'I7: postings cannot be updated');

select throws_ok(
  $sql$ delete from public.postings where entry_id = (select id from pg_temp.ctx where k = 'e1') $sql$,
  '23514', null, 'I7: postings cannot be deleted');

select throws_ok(
  $sql$ delete from public.journal_entries where id = (select id from pg_temp.ctx where k = 'e1') $sql$,
  '23514', null, 'I7: journal entries cannot be deleted');

select throws_ok(
  $sql$ update public.journal_entries set entry_date = '2026-11-09' where id = (select id from pg_temp.ctx where k = 'e1') $sql$,
  '23514', null, 'I7: a posted entry can only change by being voided');

select pg_temp.login('11111111-1111-4111-8111-111111111111');
select lives_ok(
  $sql$ select public.void_entry((select id from pg_temp.ctx where k = 'e1'), 'test') $sql$,
  'the owner can void an entry');
reset role;

select throws_ok(
  $sql$ update public.journal_entries set void_reason = 'changed' where id = (select id from pg_temp.ctx where k = 'e1') $sql$,
  '23514', null, 'I7: a voided entry is immutable');

select is(
  (select count(*)::int from public.audit_log where workspace_id = pg_temp.ws() and table_name = 'journal_entries'),
  2, 'audit log recorded the entry insert and its void');

select * from finish();
rollback;
