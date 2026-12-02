-- =============================================================================
-- GENERATED FILE — do not edit.
-- Source: packages/contracts/vectors/*.json
-- Regenerate: node packages/contracts/scripts/gen-sql-tests.mjs
-- =============================================================================
begin;
create extension if not exists pgtap with schema extensions;
set local search_path = public, extensions;

select plan(143);

-- Test user (synthetic).
insert into auth.users (id, instance_id, aud, role, email, raw_app_meta_data, raw_user_meta_data, created_at, updated_at)
values ('7e57a000-0000-4000-8000-000000000001', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated',
        'vectors@example.test', '{}', '{}', now(), now());

-- Lookup helpers (run as the caller, so RLS applies).
create function pg_temp.ws(p_name text) returns uuid language sql stable as
  $fn$ select id from public.workspaces where name = p_name $fn$;
create function pg_temp.acct(p_ws text, p_name text) returns uuid language sql stable as
  $fn$ select a.id from public.ledger_accounts a join public.workspaces w on w.id = a.workspace_id
       where w.name = p_ws and a.name = p_name and a.archived_at is null $fn$;

select is(private.convert_minor(10000::bigint, '2650'::numeric, 2::smallint, 2::smallint), 26500000::bigint, 'fx: whole_rate');
select is(private.convert_minor(1234::bigint, '2650.25'::numeric, 2::smallint, 2::smallint), 3270408::bigint, 'fx: half_rounds_down_to_even');
select is(private.convert_minor(1238::bigint, '2650.25'::numeric, 2::smallint, 2::smallint), 3281010::bigint, 'fx: half_rounds_up_to_even');
select is(private.convert_minor(-1234::bigint, '2650.25'::numeric, 2::smallint, 2::smallint), -3270408::bigint, 'fx: negative_half_down');
select is(private.convert_minor(-1238::bigint, '2650.25'::numeric, 2::smallint, 2::smallint), -3281010::bigint, 'fx: negative_half_up');
select is(private.convert_minor(5::bigint, '0.5'::numeric, 2::smallint, 2::smallint), 2::bigint, 'fx: small_half_to_even_down');
select is(private.convert_minor(7::bigint, '0.5'::numeric, 2::smallint, 2::smallint), 4::bigint, 'fx: small_half_to_even_up');
select is(private.convert_minor(1000::bigint, '0.6789'::numeric, 0::smallint, 2::smallint), 67890::bigint, 'fx: zero_exponent_source');
select is(private.convert_minor(12345::bigint, '1.47'::numeric, 2::smallint, 0::smallint), 181::bigint, 'fx: zero_exponent_target');

-- Act as the test user from here on (RLS applies).
select set_config('request.jwt.claims', '{"sub":"7e57a000-0000-4000-8000-000000000001","role":"authenticated"}', true);
set local role authenticated;

-- ===== salary_and_expense: Income and expense are counted; balances follow postings.
select ok(public.create_workspace('vector:salary_and_expense') is not null, 'salary_and_expense: workspace created');
insert into public.ledger_accounts (workspace_id, kind, subtype, name, currency, is_spendable) values (pg_temp.ws('vector:salary_and_expense'), 'asset', 'cash', 'Cash', 'TZS', true);
insert into public.ledger_accounts (workspace_id, kind, subtype, name, currency, is_spendable) values (pg_temp.ws('vector:salary_and_expense'), 'asset', 'bank', 'Bank', 'TZS', true);
select ok(public.post_entry(jsonb_build_object(
    'workspace_id', pg_temp.ws('vector:salary_and_expense'),
    'client_ref', '1584f9c6-7b05-4006-89a0-4b5ce9a88d86',
    'entry_type', 'opening_balance',
    'entry_date', '2026-11-01',
    'lines', jsonb_build_array(
      jsonb_build_object('account_id', pg_temp.acct('vector:salary_and_expense', 'Cash'), 'amount_minor', '10000000'),
      jsonb_build_object('account_id', pg_temp.acct('vector:salary_and_expense', 'Opening balances'), 'amount_minor', '-10000000', 'currency', 'TZS')))) is not null, 'salary_and_expense: posts open');
select ok(public.post_entry(jsonb_build_object(
    'workspace_id', pg_temp.ws('vector:salary_and_expense'),
    'client_ref', '52c77524-7b3f-45df-8832-eb71d35f9dc8',
    'entry_type', 'income',
    'entry_date', '2026-11-25',
    'lines', jsonb_build_array(
      jsonb_build_object('account_id', pg_temp.acct('vector:salary_and_expense', 'Bank'), 'amount_minor', '100000000'),
      jsonb_build_object('account_id', pg_temp.acct('vector:salary_and_expense', 'Salary'), 'amount_minor', '-100000000', 'currency', 'TZS')))) is not null, 'salary_and_expense: posts salary');
select ok(public.post_entry(jsonb_build_object(
    'workspace_id', pg_temp.ws('vector:salary_and_expense'),
    'client_ref', 'a55813c7-56f4-4237-8257-b3ea7332ff63',
    'entry_type', 'expense',
    'entry_date', '2026-11-02',
    'lines', jsonb_build_array(
      jsonb_build_object('account_id', pg_temp.acct('vector:salary_and_expense', 'Food & groceries'), 'amount_minor', '500000', 'currency', 'TZS'),
      jsonb_build_object('account_id', pg_temp.acct('vector:salary_and_expense', 'Cash'), 'amount_minor', '-500000')))) is not null, 'salary_and_expense: posts lunch');
select is((select coalesce(sum(amount_base_minor::bigint), 0)::text from public.report_income_expense(pg_temp.ws('vector:salary_and_expense'), '2026-11-01', '2026-11-30') where kind = 'income'), '100000000', 'salary_and_expense: income total');
select is((select coalesce(sum(amount_base_minor::bigint), 0)::text from public.report_income_expense(pg_temp.ws('vector:salary_and_expense'), '2026-11-01', '2026-11-30') where kind = 'expense'), '500000', 'salary_and_expense: expense total');
select is((select count(*)::int from public.report_income_expense(pg_temp.ws('vector:salary_and_expense'), '2026-11-01', '2026-11-30') where amount_base_minor <> '0'), 2, 'salary_and_expense: number of categories with activity');
select is((select amount_base_minor from public.report_income_expense(pg_temp.ws('vector:salary_and_expense'), '2026-11-01', '2026-11-30') where account_name = 'Salary'), '100000000', 'salary_and_expense: category Salary');
select is((select amount_base_minor from public.report_income_expense(pg_temp.ws('vector:salary_and_expense'), '2026-11-01', '2026-11-30') where account_name = 'Food & groceries'), '500000', 'salary_and_expense: category Food & groceries');
select is((select balance_minor from public.account_balances(pg_temp.ws('vector:salary_and_expense')) where name = 'Cash'), '9500000', 'salary_and_expense: balance Cash');
select is((select balance_minor from public.account_balances(pg_temp.ws('vector:salary_and_expense')) where name = 'Bank'), '100000000', 'salary_and_expense: balance Bank');
select is((select count(*)::int from public.journal_entries where workspace_id = pg_temp.ws('vector:salary_and_expense')), 3, 'salary_and_expense: entry count');
select is((select coalesce(sum(base_balance_minor::bigint), 0)::text from public.account_balances(pg_temp.ws('vector:salary_and_expense'))), '0', 'salary_and_expense: trial balance is zero');

-- ===== transfer_with_fee: A transfer is never income or expense; only its fee is an expense.
select ok(public.create_workspace('vector:transfer_with_fee') is not null, 'transfer_with_fee: workspace created');
insert into public.ledger_accounts (workspace_id, kind, subtype, name, currency, is_spendable) values (pg_temp.ws('vector:transfer_with_fee'), 'asset', 'mobile_money', 'M-Pesa', 'TZS', true);
insert into public.ledger_accounts (workspace_id, kind, subtype, name, currency, is_spendable) values (pg_temp.ws('vector:transfer_with_fee'), 'asset', 'cash', 'Cash', 'TZS', true);
select ok(public.post_entry(jsonb_build_object(
    'workspace_id', pg_temp.ws('vector:transfer_with_fee'),
    'client_ref', '9cef19ac-dfb2-424f-86ae-b13a8a1aa350',
    'entry_type', 'opening_balance',
    'entry_date', '2026-11-01',
    'lines', jsonb_build_array(
      jsonb_build_object('account_id', pg_temp.acct('vector:transfer_with_fee', 'M-Pesa'), 'amount_minor', '50000000'),
      jsonb_build_object('account_id', pg_temp.acct('vector:transfer_with_fee', 'Opening balances'), 'amount_minor', '-50000000', 'currency', 'TZS')))) is not null, 'transfer_with_fee: posts open');
select ok(public.post_entry(jsonb_build_object(
    'workspace_id', pg_temp.ws('vector:transfer_with_fee'),
    'client_ref', '4c3ec60f-38e9-41e1-8126-dce743d5c059',
    'entry_type', 'transfer',
    'entry_date', '2026-11-03',
    'lines', jsonb_build_array(
      jsonb_build_object('account_id', pg_temp.acct('vector:transfer_with_fee', 'Cash'), 'amount_minor', '10000000'),
      jsonb_build_object('account_id', pg_temp.acct('vector:transfer_with_fee', 'Fees & charges'), 'amount_minor', '200000', 'currency', 'TZS'),
      jsonb_build_object('account_id', pg_temp.acct('vector:transfer_with_fee', 'M-Pesa'), 'amount_minor', '-10200000')))) is not null, 'transfer_with_fee: posts withdraw');
select is((select coalesce(sum(amount_base_minor::bigint), 0)::text from public.report_income_expense(pg_temp.ws('vector:transfer_with_fee'), '2026-11-01', '2026-11-30') where kind = 'income'), '0', 'transfer_with_fee: income total');
select is((select coalesce(sum(amount_base_minor::bigint), 0)::text from public.report_income_expense(pg_temp.ws('vector:transfer_with_fee'), '2026-11-01', '2026-11-30') where kind = 'expense'), '200000', 'transfer_with_fee: expense total');
select is((select count(*)::int from public.report_income_expense(pg_temp.ws('vector:transfer_with_fee'), '2026-11-01', '2026-11-30') where amount_base_minor <> '0'), 1, 'transfer_with_fee: number of categories with activity');
select is((select amount_base_minor from public.report_income_expense(pg_temp.ws('vector:transfer_with_fee'), '2026-11-01', '2026-11-30') where account_name = 'Fees & charges'), '200000', 'transfer_with_fee: category Fees & charges');
select is((select balance_minor from public.account_balances(pg_temp.ws('vector:transfer_with_fee')) where name = 'M-Pesa'), '39800000', 'transfer_with_fee: balance M-Pesa');
select is((select balance_minor from public.account_balances(pg_temp.ws('vector:transfer_with_fee')) where name = 'Cash'), '10000000', 'transfer_with_fee: balance Cash');
select is((select count(*)::int from public.journal_entries where workspace_id = pg_temp.ws('vector:transfer_with_fee')), 2, 'transfer_with_fee: entry count');
select is((select coalesce(sum(base_balance_minor::bigint), 0)::text from public.account_balances(pg_temp.ws('vector:transfer_with_fee'))), '0', 'transfer_with_fee: trial balance is zero');

-- ===== split_expense: One payment split across two categories; parts sum exactly.
select ok(public.create_workspace('vector:split_expense') is not null, 'split_expense: workspace created');
insert into public.ledger_accounts (workspace_id, kind, subtype, name, currency, is_spendable) values (pg_temp.ws('vector:split_expense'), 'asset', 'mobile_money', 'M-Pesa', 'TZS', true);
select ok(public.post_entry(jsonb_build_object(
    'workspace_id', pg_temp.ws('vector:split_expense'),
    'client_ref', 'f16c0d2a-4dbb-404a-8e75-4c1a60d517e0',
    'entry_type', 'opening_balance',
    'entry_date', '2026-11-01',
    'lines', jsonb_build_array(
      jsonb_build_object('account_id', pg_temp.acct('vector:split_expense', 'M-Pesa'), 'amount_minor', '50000000'),
      jsonb_build_object('account_id', pg_temp.acct('vector:split_expense', 'Opening balances'), 'amount_minor', '-50000000', 'currency', 'TZS')))) is not null, 'split_expense: posts open');
select ok(public.post_entry(jsonb_build_object(
    'workspace_id', pg_temp.ws('vector:split_expense'),
    'client_ref', 'eaaef05e-0f1a-4547-8262-dec7adb40118',
    'entry_type', 'expense',
    'entry_date', '2026-11-04',
    'lines', jsonb_build_array(
      jsonb_build_object('account_id', pg_temp.acct('vector:split_expense', 'Food & groceries'), 'amount_minor', '2000000', 'currency', 'TZS', 'memo', 'groceries'),
      jsonb_build_object('account_id', pg_temp.acct('vector:split_expense', 'Household'), 'amount_minor', '1000000', 'currency', 'TZS', 'memo', 'soap'),
      jsonb_build_object('account_id', pg_temp.acct('vector:split_expense', 'M-Pesa'), 'amount_minor', '-3000000')))) is not null, 'split_expense: posts shop');
select is((select coalesce(sum(amount_base_minor::bigint), 0)::text from public.report_income_expense(pg_temp.ws('vector:split_expense'), '2026-11-01', '2026-11-30') where kind = 'income'), '0', 'split_expense: income total');
select is((select coalesce(sum(amount_base_minor::bigint), 0)::text from public.report_income_expense(pg_temp.ws('vector:split_expense'), '2026-11-01', '2026-11-30') where kind = 'expense'), '3000000', 'split_expense: expense total');
select is((select count(*)::int from public.report_income_expense(pg_temp.ws('vector:split_expense'), '2026-11-01', '2026-11-30') where amount_base_minor <> '0'), 2, 'split_expense: number of categories with activity');
select is((select amount_base_minor from public.report_income_expense(pg_temp.ws('vector:split_expense'), '2026-11-01', '2026-11-30') where account_name = 'Food & groceries'), '2000000', 'split_expense: category Food & groceries');
select is((select amount_base_minor from public.report_income_expense(pg_temp.ws('vector:split_expense'), '2026-11-01', '2026-11-30') where account_name = 'Household'), '1000000', 'split_expense: category Household');
select is((select balance_minor from public.account_balances(pg_temp.ws('vector:split_expense')) where name = 'M-Pesa'), '47000000', 'split_expense: balance M-Pesa');
select is((select count(*)::int from public.journal_entries where workspace_id = pg_temp.ws('vector:split_expense')), 2, 'split_expense: entry count');
select is((select coalesce(sum(base_balance_minor::bigint), 0)::text from public.account_balances(pg_temp.ws('vector:split_expense'))), '0', 'split_expense: trial balance is zero');

-- ===== chama_contribution_is_savings: A chama contribution moves money into a savings asset, not into expenses.
select ok(public.create_workspace('vector:chama_contribution_is_savings') is not null, 'chama_contribution_is_savings: workspace created');
insert into public.ledger_accounts (workspace_id, kind, subtype, name, currency, is_spendable) values (pg_temp.ws('vector:chama_contribution_is_savings'), 'asset', 'mobile_money', 'M-Pesa', 'TZS', true);
insert into public.ledger_accounts (workspace_id, kind, subtype, name, currency, is_spendable) values (pg_temp.ws('vector:chama_contribution_is_savings'), 'asset', 'chama', 'Chama', 'TZS', false);
select ok(public.post_entry(jsonb_build_object(
    'workspace_id', pg_temp.ws('vector:chama_contribution_is_savings'),
    'client_ref', 'e0d1c83a-face-4fd1-8f9d-926e92ddac21',
    'entry_type', 'opening_balance',
    'entry_date', '2026-11-01',
    'lines', jsonb_build_array(
      jsonb_build_object('account_id', pg_temp.acct('vector:chama_contribution_is_savings', 'M-Pesa'), 'amount_minor', '50000000'),
      jsonb_build_object('account_id', pg_temp.acct('vector:chama_contribution_is_savings', 'Opening balances'), 'amount_minor', '-50000000', 'currency', 'TZS')))) is not null, 'chama_contribution_is_savings: posts open');
select ok(public.post_entry(jsonb_build_object(
    'workspace_id', pg_temp.ws('vector:chama_contribution_is_savings'),
    'client_ref', '07de3da7-69f6-4aa4-813d-afb1667d83c7',
    'entry_type', 'transfer',
    'entry_date', '2026-11-08',
    'lines', jsonb_build_array(
      jsonb_build_object('account_id', pg_temp.acct('vector:chama_contribution_is_savings', 'Chama'), 'amount_minor', '5000000'),
      jsonb_build_object('account_id', pg_temp.acct('vector:chama_contribution_is_savings', 'M-Pesa'), 'amount_minor', '-5000000')))) is not null, 'chama_contribution_is_savings: posts contribution');
select is((select coalesce(sum(amount_base_minor::bigint), 0)::text from public.report_income_expense(pg_temp.ws('vector:chama_contribution_is_savings'), '2026-11-01', '2026-11-30') where kind = 'income'), '0', 'chama_contribution_is_savings: income total');
select is((select coalesce(sum(amount_base_minor::bigint), 0)::text from public.report_income_expense(pg_temp.ws('vector:chama_contribution_is_savings'), '2026-11-01', '2026-11-30') where kind = 'expense'), '0', 'chama_contribution_is_savings: expense total');
select is((select count(*)::int from public.report_income_expense(pg_temp.ws('vector:chama_contribution_is_savings'), '2026-11-01', '2026-11-30') where amount_base_minor <> '0'), 0, 'chama_contribution_is_savings: number of categories with activity');
select is((select balance_minor from public.account_balances(pg_temp.ws('vector:chama_contribution_is_savings')) where name = 'M-Pesa'), '45000000', 'chama_contribution_is_savings: balance M-Pesa');
select is((select balance_minor from public.account_balances(pg_temp.ws('vector:chama_contribution_is_savings')) where name = 'Chama'), '5000000', 'chama_contribution_is_savings: balance Chama');
select is((select count(*)::int from public.journal_entries where workspace_id = pg_temp.ws('vector:chama_contribution_is_savings')), 2, 'chama_contribution_is_savings: entry count');
select is((select coalesce(sum(base_balance_minor::bigint), 0)::text from public.account_balances(pg_temp.ws('vector:chama_contribution_is_savings'))), '0', 'chama_contribution_is_savings: trial balance is zero');

-- ===== employer_advance_cycle: Paying on the employer's behalf and being repaid are transfers; only the unrecovered part becomes an expense.
select ok(public.create_workspace('vector:employer_advance_cycle') is not null, 'employer_advance_cycle: workspace created');
insert into public.ledger_accounts (workspace_id, kind, subtype, name, currency, is_spendable) values (pg_temp.ws('vector:employer_advance_cycle'), 'asset', 'cash', 'Cash', 'TZS', true);
insert into public.ledger_accounts (workspace_id, kind, subtype, name, currency, is_spendable) values (pg_temp.ws('vector:employer_advance_cycle'), 'asset', 'mobile_money', 'M-Pesa', 'TZS', true);
insert into public.ledger_accounts (workspace_id, kind, subtype, name, currency, is_spendable) values (pg_temp.ws('vector:employer_advance_cycle'), 'asset', 'receivable', 'Employer advances', 'TZS', false);
select ok(public.post_entry(jsonb_build_object(
    'workspace_id', pg_temp.ws('vector:employer_advance_cycle'),
    'client_ref', '68b53ac7-95d5-474c-88e2-1df625d0a018',
    'entry_type', 'opening_balance',
    'entry_date', '2026-11-01',
    'lines', jsonb_build_array(
      jsonb_build_object('account_id', pg_temp.acct('vector:employer_advance_cycle', 'Cash'), 'amount_minor', '50000000'),
      jsonb_build_object('account_id', pg_temp.acct('vector:employer_advance_cycle', 'Opening balances'), 'amount_minor', '-50000000', 'currency', 'TZS')))) is not null, 'employer_advance_cycle: posts open');
select ok(public.post_entry(jsonb_build_object(
    'workspace_id', pg_temp.ws('vector:employer_advance_cycle'),
    'client_ref', '90ac4d02-a237-422d-87c8-6bd9afea0330',
    'entry_type', 'transfer',
    'entry_date', '2026-11-05',
    'lines', jsonb_build_array(
      jsonb_build_object('account_id', pg_temp.acct('vector:employer_advance_cycle', 'Employer advances'), 'amount_minor', '30000000'),
      jsonb_build_object('account_id', pg_temp.acct('vector:employer_advance_cycle', 'Cash'), 'amount_minor', '-30000000')))) is not null, 'employer_advance_cycle: posts advance');
select ok(public.post_entry(jsonb_build_object(
    'workspace_id', pg_temp.ws('vector:employer_advance_cycle'),
    'client_ref', 'd4a2c8ce-b61c-4248-8fe8-01e755e9cfd4',
    'entry_type', 'transfer',
    'entry_date', '2026-11-20',
    'lines', jsonb_build_array(
      jsonb_build_object('account_id', pg_temp.acct('vector:employer_advance_cycle', 'M-Pesa'), 'amount_minor', '25000000'),
      jsonb_build_object('account_id', pg_temp.acct('vector:employer_advance_cycle', 'Employer advances'), 'amount_minor', '-25000000')))) is not null, 'employer_advance_cycle: posts repaid');
select ok(public.post_entry(jsonb_build_object(
    'workspace_id', pg_temp.ws('vector:employer_advance_cycle'),
    'client_ref', '190dbe92-9184-4c88-8ad4-d9e1553a3297',
    'entry_type', 'write_off',
    'entry_date', '2026-11-30',
    'lines', jsonb_build_array(
      jsonb_build_object('account_id', pg_temp.acct('vector:employer_advance_cycle', 'Unrecovered costs'), 'amount_minor', '5000000', 'currency', 'TZS'),
      jsonb_build_object('account_id', pg_temp.acct('vector:employer_advance_cycle', 'Employer advances'), 'amount_minor', '-5000000')))) is not null, 'employer_advance_cycle: posts writeoff');
select is((select coalesce(sum(amount_base_minor::bigint), 0)::text from public.report_income_expense(pg_temp.ws('vector:employer_advance_cycle'), '2026-11-01', '2026-11-30') where kind = 'income'), '0', 'employer_advance_cycle: income total');
select is((select coalesce(sum(amount_base_minor::bigint), 0)::text from public.report_income_expense(pg_temp.ws('vector:employer_advance_cycle'), '2026-11-01', '2026-11-30') where kind = 'expense'), '5000000', 'employer_advance_cycle: expense total');
select is((select count(*)::int from public.report_income_expense(pg_temp.ws('vector:employer_advance_cycle'), '2026-11-01', '2026-11-30') where amount_base_minor <> '0'), 1, 'employer_advance_cycle: number of categories with activity');
select is((select amount_base_minor from public.report_income_expense(pg_temp.ws('vector:employer_advance_cycle'), '2026-11-01', '2026-11-30') where account_name = 'Unrecovered costs'), '5000000', 'employer_advance_cycle: category Unrecovered costs');
select is((select balance_minor from public.account_balances(pg_temp.ws('vector:employer_advance_cycle')) where name = 'Cash'), '20000000', 'employer_advance_cycle: balance Cash');
select is((select balance_minor from public.account_balances(pg_temp.ws('vector:employer_advance_cycle')) where name = 'M-Pesa'), '25000000', 'employer_advance_cycle: balance M-Pesa');
select is((select balance_minor from public.account_balances(pg_temp.ws('vector:employer_advance_cycle')) where name = 'Employer advances'), '0', 'employer_advance_cycle: balance Employer advances');
select is((select count(*)::int from public.journal_entries where workspace_id = pg_temp.ws('vector:employer_advance_cycle')), 4, 'employer_advance_cycle: entry count');
select is((select coalesce(sum(base_balance_minor::bigint), 0)::text from public.account_balances(pg_temp.ws('vector:employer_advance_cycle'))), '0', 'employer_advance_cycle: trial balance is zero');

-- ===== loan_repayment: Loan principal repayment is a transfer; only interest is an expense.
select ok(public.create_workspace('vector:loan_repayment') is not null, 'loan_repayment: workspace created');
insert into public.ledger_accounts (workspace_id, kind, subtype, name, currency, is_spendable) values (pg_temp.ws('vector:loan_repayment'), 'asset', 'bank', 'Bank', 'TZS', true);
insert into public.ledger_accounts (workspace_id, kind, subtype, name, currency, is_spendable) values (pg_temp.ws('vector:loan_repayment'), 'liability', 'loan', 'Loan', 'TZS', false);
select ok(public.post_entry(jsonb_build_object(
    'workspace_id', pg_temp.ws('vector:loan_repayment'),
    'client_ref', 'f7faee9b-5083-4dcc-88ba-116bde64aa28',
    'entry_type', 'opening_balance',
    'entry_date', '2026-11-01',
    'lines', jsonb_build_array(
      jsonb_build_object('account_id', pg_temp.acct('vector:loan_repayment', 'Bank'), 'amount_minor', '200000000'),
      jsonb_build_object('account_id', pg_temp.acct('vector:loan_repayment', 'Loan'), 'amount_minor', '-100000000'),
      jsonb_build_object('account_id', pg_temp.acct('vector:loan_repayment', 'Opening balances'), 'amount_minor', '-100000000', 'currency', 'TZS')))) is not null, 'loan_repayment: posts open');
select ok(public.post_entry(jsonb_build_object(
    'workspace_id', pg_temp.ws('vector:loan_repayment'),
    'client_ref', '5832df70-5826-43ea-8bad-f73d117897fa',
    'entry_type', 'debt_payment',
    'entry_date', '2026-11-28',
    'lines', jsonb_build_array(
      jsonb_build_object('account_id', pg_temp.acct('vector:loan_repayment', 'Loan'), 'amount_minor', '10000000'),
      jsonb_build_object('account_id', pg_temp.acct('vector:loan_repayment', 'Fees & charges'), 'amount_minor', '1000000', 'currency', 'TZS', 'memo', 'interest'),
      jsonb_build_object('account_id', pg_temp.acct('vector:loan_repayment', 'Bank'), 'amount_minor', '-11000000')))) is not null, 'loan_repayment: posts repay');
select is((select coalesce(sum(amount_base_minor::bigint), 0)::text from public.report_income_expense(pg_temp.ws('vector:loan_repayment'), '2026-11-01', '2026-11-30') where kind = 'income'), '0', 'loan_repayment: income total');
select is((select coalesce(sum(amount_base_minor::bigint), 0)::text from public.report_income_expense(pg_temp.ws('vector:loan_repayment'), '2026-11-01', '2026-11-30') where kind = 'expense'), '1000000', 'loan_repayment: expense total');
select is((select count(*)::int from public.report_income_expense(pg_temp.ws('vector:loan_repayment'), '2026-11-01', '2026-11-30') where amount_base_minor <> '0'), 1, 'loan_repayment: number of categories with activity');
select is((select amount_base_minor from public.report_income_expense(pg_temp.ws('vector:loan_repayment'), '2026-11-01', '2026-11-30') where account_name = 'Fees & charges'), '1000000', 'loan_repayment: category Fees & charges');
select is((select balance_minor from public.account_balances(pg_temp.ws('vector:loan_repayment')) where name = 'Bank'), '189000000', 'loan_repayment: balance Bank');
select is((select balance_minor from public.account_balances(pg_temp.ws('vector:loan_repayment')) where name = 'Loan'), '-90000000', 'loan_repayment: balance Loan');
select is((select count(*)::int from public.journal_entries where workspace_id = pg_temp.ws('vector:loan_repayment')), 2, 'loan_repayment: entry count');
select is((select coalesce(sum(base_balance_minor::bigint), 0)::text from public.account_balances(pg_temp.ws('vector:loan_repayment'))), '0', 'loan_repayment: trial balance is zero');

-- ===== foreign_currency_expense: A USD expense converts to TZS with banker's rounding; native and base balances both tracked.
select ok(public.create_workspace('vector:foreign_currency_expense') is not null, 'foreign_currency_expense: workspace created');
insert into public.ledger_accounts (workspace_id, kind, subtype, name, currency, is_spendable) values (pg_temp.ws('vector:foreign_currency_expense'), 'asset', 'cash', 'USD cash', 'USD', true);
select ok(public.post_entry(jsonb_build_object(
    'workspace_id', pg_temp.ws('vector:foreign_currency_expense'),
    'client_ref', '55f6d6d9-55ba-4d0e-8cf7-af8d6ab0d304',
    'entry_type', 'opening_balance',
    'entry_date', '2026-11-01',
    'fx_rates', '{"USD":"2650"}'::jsonb,
    'lines', jsonb_build_array(
      jsonb_build_object('account_id', pg_temp.acct('vector:foreign_currency_expense', 'USD cash'), 'amount_minor', '10000'),
      jsonb_build_object('account_id', pg_temp.acct('vector:foreign_currency_expense', 'Opening balances'), 'amount_minor', '-10000', 'currency', 'USD')))) is not null, 'foreign_currency_expense: posts open');
select ok(public.post_entry(jsonb_build_object(
    'workspace_id', pg_temp.ws('vector:foreign_currency_expense'),
    'client_ref', '8cac7081-22bf-4fbf-82d2-6f9b274802fd',
    'entry_type', 'expense',
    'entry_date', '2026-11-10',
    'fx_rates', '{"USD":"2650.25"}'::jsonb,
    'lines', jsonb_build_array(
      jsonb_build_object('account_id', pg_temp.acct('vector:foreign_currency_expense', 'Food & groceries'), 'amount_minor', '1234', 'currency', 'USD'),
      jsonb_build_object('account_id', pg_temp.acct('vector:foreign_currency_expense', 'USD cash'), 'amount_minor', '-1234')))) is not null, 'foreign_currency_expense: posts meal');
select is((select coalesce(sum(amount_base_minor::bigint), 0)::text from public.report_income_expense(pg_temp.ws('vector:foreign_currency_expense'), '2026-11-01', '2026-11-30') where kind = 'income'), '0', 'foreign_currency_expense: income total');
select is((select coalesce(sum(amount_base_minor::bigint), 0)::text from public.report_income_expense(pg_temp.ws('vector:foreign_currency_expense'), '2026-11-01', '2026-11-30') where kind = 'expense'), '3270408', 'foreign_currency_expense: expense total');
select is((select count(*)::int from public.report_income_expense(pg_temp.ws('vector:foreign_currency_expense'), '2026-11-01', '2026-11-30') where amount_base_minor <> '0'), 1, 'foreign_currency_expense: number of categories with activity');
select is((select amount_base_minor from public.report_income_expense(pg_temp.ws('vector:foreign_currency_expense'), '2026-11-01', '2026-11-30') where account_name = 'Food & groceries'), '3270408', 'foreign_currency_expense: category Food & groceries');
select is((select balance_minor from public.account_balances(pg_temp.ws('vector:foreign_currency_expense')) where name = 'USD cash'), '8766', 'foreign_currency_expense: balance USD cash');
select is((select base_balance_minor from public.account_balances(pg_temp.ws('vector:foreign_currency_expense')) where name = 'USD cash'), '23229592', 'foreign_currency_expense: base balance USD cash');
select is((select count(*)::int from public.journal_entries where workspace_id = pg_temp.ws('vector:foreign_currency_expense')), 2, 'foreign_currency_expense: entry count');
select is((select coalesce(sum(base_balance_minor::bigint), 0)::text from public.account_balances(pg_temp.ws('vector:foreign_currency_expense'))), '0', 'foreign_currency_expense: trial balance is zero');

-- ===== exchange_usd_to_tzs: Exchanging currency is not income or expense; FX clearing nets to zero in base currency and the implied rate is stored.
select ok(public.create_workspace('vector:exchange_usd_to_tzs') is not null, 'exchange_usd_to_tzs: workspace created');
insert into public.ledger_accounts (workspace_id, kind, subtype, name, currency, is_spendable) values (pg_temp.ws('vector:exchange_usd_to_tzs'), 'asset', 'cash', 'USD cash', 'USD', true);
insert into public.ledger_accounts (workspace_id, kind, subtype, name, currency, is_spendable) values (pg_temp.ws('vector:exchange_usd_to_tzs'), 'asset', 'mobile_money', 'M-Pesa', 'TZS', true);
select ok(public.post_entry(jsonb_build_object(
    'workspace_id', pg_temp.ws('vector:exchange_usd_to_tzs'),
    'client_ref', 'cdef49c2-04b4-4f10-841d-c9efefe6304b',
    'entry_type', 'opening_balance',
    'entry_date', '2026-11-01',
    'fx_rates', '{"USD":"2650"}'::jsonb,
    'lines', jsonb_build_array(
      jsonb_build_object('account_id', pg_temp.acct('vector:exchange_usd_to_tzs', 'USD cash'), 'amount_minor', '10000'),
      jsonb_build_object('account_id', pg_temp.acct('vector:exchange_usd_to_tzs', 'Opening balances'), 'amount_minor', '-10000', 'currency', 'USD')))) is not null, 'exchange_usd_to_tzs: posts open');
select ok(public.post_entry(jsonb_build_object(
    'workspace_id', pg_temp.ws('vector:exchange_usd_to_tzs'),
    'client_ref', 'b0c7c7aa-238c-4c12-8508-eb11c9a38ea8',
    'entry_type', 'exchange',
    'entry_date', '2026-11-12',
    'lines', jsonb_build_array(
      jsonb_build_object('account_id', pg_temp.acct('vector:exchange_usd_to_tzs', 'M-Pesa'), 'amount_minor', '13300000'),
      jsonb_build_object('account_id', pg_temp.acct('vector:exchange_usd_to_tzs', 'USD cash'), 'amount_minor', '-5000')))) is not null, 'exchange_usd_to_tzs: posts exchange');
select is((select coalesce(sum(amount_base_minor::bigint), 0)::text from public.report_income_expense(pg_temp.ws('vector:exchange_usd_to_tzs'), '2026-11-01', '2026-11-30') where kind = 'income'), '0', 'exchange_usd_to_tzs: income total');
select is((select coalesce(sum(amount_base_minor::bigint), 0)::text from public.report_income_expense(pg_temp.ws('vector:exchange_usd_to_tzs'), '2026-11-01', '2026-11-30') where kind = 'expense'), '0', 'exchange_usd_to_tzs: expense total');
select is((select count(*)::int from public.report_income_expense(pg_temp.ws('vector:exchange_usd_to_tzs'), '2026-11-01', '2026-11-30') where amount_base_minor <> '0'), 0, 'exchange_usd_to_tzs: number of categories with activity');
select is((select balance_minor from public.account_balances(pg_temp.ws('vector:exchange_usd_to_tzs')) where name = 'USD cash'), '5000', 'exchange_usd_to_tzs: balance USD cash');
select is((select balance_minor from public.account_balances(pg_temp.ws('vector:exchange_usd_to_tzs')) where name = 'M-Pesa'), '13300000', 'exchange_usd_to_tzs: balance M-Pesa');
select is((select base_balance_minor from public.account_balances(pg_temp.ws('vector:exchange_usd_to_tzs')) where name = 'USD cash'), '13200000', 'exchange_usd_to_tzs: base balance USD cash');
select is((select base_balance_minor from public.account_balances(pg_temp.ws('vector:exchange_usd_to_tzs')) where name = 'M-Pesa'), '13300000', 'exchange_usd_to_tzs: base balance M-Pesa');
select is((select base_balance_minor from public.account_balances(pg_temp.ws('vector:exchange_usd_to_tzs')) where name = 'FX clearing'), '0', 'exchange_usd_to_tzs: base balance FX clearing');
select is((select fx_rate from public.journal_entries where client_ref = 'b0c7c7aa-238c-4c12-8508-eb11c9a38ea8'), '2660'::numeric, 'exchange_usd_to_tzs: stored rate for exchange');
select is((select count(*)::int from public.journal_entries where workspace_id = pg_temp.ws('vector:exchange_usd_to_tzs')), 2, 'exchange_usd_to_tzs: entry count');
select is((select coalesce(sum(base_balance_minor::bigint), 0)::text from public.account_balances(pg_temp.ws('vector:exchange_usd_to_tzs'))), '0', 'exchange_usd_to_tzs: trial balance is zero');

-- ===== void_removes_from_reports: A voided entry disappears from balances and reports but stays in history.
select ok(public.create_workspace('vector:void_removes_from_reports') is not null, 'void_removes_from_reports: workspace created');
insert into public.ledger_accounts (workspace_id, kind, subtype, name, currency, is_spendable) values (pg_temp.ws('vector:void_removes_from_reports'), 'asset', 'cash', 'Cash', 'TZS', true);
select ok(public.post_entry(jsonb_build_object(
    'workspace_id', pg_temp.ws('vector:void_removes_from_reports'),
    'client_ref', '6550dd91-4ff5-4140-8bac-4b337996afbd',
    'entry_type', 'opening_balance',
    'entry_date', '2026-11-01',
    'lines', jsonb_build_array(
      jsonb_build_object('account_id', pg_temp.acct('vector:void_removes_from_reports', 'Cash'), 'amount_minor', '10000000'),
      jsonb_build_object('account_id', pg_temp.acct('vector:void_removes_from_reports', 'Opening balances'), 'amount_minor', '-10000000', 'currency', 'TZS')))) is not null, 'void_removes_from_reports: posts open');
select ok(public.post_entry(jsonb_build_object(
    'workspace_id', pg_temp.ws('vector:void_removes_from_reports'),
    'client_ref', 'e9916c70-446e-43f5-8d15-c4e6424bfc1e',
    'entry_type', 'expense',
    'entry_date', '2026-11-05',
    'lines', jsonb_build_array(
      jsonb_build_object('account_id', pg_temp.acct('vector:void_removes_from_reports', 'Food & groceries'), 'amount_minor', '1000000', 'currency', 'TZS'),
      jsonb_build_object('account_id', pg_temp.acct('vector:void_removes_from_reports', 'Cash'), 'amount_minor', '-1000000')))) is not null, 'void_removes_from_reports: posts food');
select ok(public.post_entry(jsonb_build_object(
    'workspace_id', pg_temp.ws('vector:void_removes_from_reports'),
    'client_ref', '86f11ece-701d-4941-8ed7-f284a3410362',
    'entry_type', 'expense',
    'entry_date', '2026-11-06',
    'lines', jsonb_build_array(
      jsonb_build_object('account_id', pg_temp.acct('vector:void_removes_from_reports', 'Transport'), 'amount_minor', '300000', 'currency', 'TZS'),
      jsonb_build_object('account_id', pg_temp.acct('vector:void_removes_from_reports', 'Cash'), 'amount_minor', '-300000')))) is not null, 'void_removes_from_reports: posts boda');
select lives_ok($sql$ select public.void_entry((select id from public.journal_entries where client_ref = '86f11ece-701d-4941-8ed7-f284a3410362'), 'Entered twice') $sql$, 'void_removes_from_reports: voids boda');
select is((select coalesce(sum(amount_base_minor::bigint), 0)::text from public.report_income_expense(pg_temp.ws('vector:void_removes_from_reports'), '2026-11-01', '2026-11-30') where kind = 'income'), '0', 'void_removes_from_reports: income total');
select is((select coalesce(sum(amount_base_minor::bigint), 0)::text from public.report_income_expense(pg_temp.ws('vector:void_removes_from_reports'), '2026-11-01', '2026-11-30') where kind = 'expense'), '1000000', 'void_removes_from_reports: expense total');
select is((select count(*)::int from public.report_income_expense(pg_temp.ws('vector:void_removes_from_reports'), '2026-11-01', '2026-11-30') where amount_base_minor <> '0'), 1, 'void_removes_from_reports: number of categories with activity');
select is((select amount_base_minor from public.report_income_expense(pg_temp.ws('vector:void_removes_from_reports'), '2026-11-01', '2026-11-30') where account_name = 'Food & groceries'), '1000000', 'void_removes_from_reports: category Food & groceries');
select is((select balance_minor from public.account_balances(pg_temp.ws('vector:void_removes_from_reports')) where name = 'Cash'), '9000000', 'void_removes_from_reports: balance Cash');
select is((select count(*)::int from public.journal_entries where workspace_id = pg_temp.ws('vector:void_removes_from_reports')), 3, 'void_removes_from_reports: entry count');
select is((select coalesce(sum(base_balance_minor::bigint), 0)::text from public.account_balances(pg_temp.ws('vector:void_removes_from_reports'))), '0', 'void_removes_from_reports: trial balance is zero');

-- ===== idempotent_retry: Retrying a post with the same client_ref returns the same entry and records nothing twice.
select ok(public.create_workspace('vector:idempotent_retry') is not null, 'idempotent_retry: workspace created');
insert into public.ledger_accounts (workspace_id, kind, subtype, name, currency, is_spendable) values (pg_temp.ws('vector:idempotent_retry'), 'asset', 'cash', 'Cash', 'TZS', true);
select ok(public.post_entry(jsonb_build_object(
    'workspace_id', pg_temp.ws('vector:idempotent_retry'),
    'client_ref', 'c3509b8e-4ce2-4641-8c22-4efcb2975778',
    'entry_type', 'opening_balance',
    'entry_date', '2026-11-01',
    'lines', jsonb_build_array(
      jsonb_build_object('account_id', pg_temp.acct('vector:idempotent_retry', 'Cash'), 'amount_minor', '10000000'),
      jsonb_build_object('account_id', pg_temp.acct('vector:idempotent_retry', 'Opening balances'), 'amount_minor', '-10000000', 'currency', 'TZS')))) is not null, 'idempotent_retry: posts open');
select ok(public.post_entry(jsonb_build_object(
    'workspace_id', pg_temp.ws('vector:idempotent_retry'),
    'client_ref', '1e5f22fb-13ef-41c8-86b1-28f6951481d4',
    'entry_type', 'expense',
    'entry_date', '2026-11-05',
    'lines', jsonb_build_array(
      jsonb_build_object('account_id', pg_temp.acct('vector:idempotent_retry', 'Food & groceries'), 'amount_minor', '500000', 'currency', 'TZS'),
      jsonb_build_object('account_id', pg_temp.acct('vector:idempotent_retry', 'Cash'), 'amount_minor', '-500000')))) is not null, 'idempotent_retry: posts food');
select is(public.post_entry(jsonb_build_object(
    'workspace_id', pg_temp.ws('vector:idempotent_retry'),
    'client_ref', '1e5f22fb-13ef-41c8-86b1-28f6951481d4',
    'entry_type', 'expense',
    'entry_date', '2026-11-05',
    'lines', jsonb_build_array(
      jsonb_build_object('account_id', pg_temp.acct('vector:idempotent_retry', 'Food & groceries'), 'amount_minor', '500000', 'currency', 'TZS'),
      jsonb_build_object('account_id', pg_temp.acct('vector:idempotent_retry', 'Cash'), 'amount_minor', '-500000')))), (select id from public.journal_entries where client_ref = '1e5f22fb-13ef-41c8-86b1-28f6951481d4'), 'idempotent_retry: retry of food returns the same entry');
select is((select coalesce(sum(amount_base_minor::bigint), 0)::text from public.report_income_expense(pg_temp.ws('vector:idempotent_retry'), '2026-11-01', '2026-11-30') where kind = 'income'), '0', 'idempotent_retry: income total');
select is((select coalesce(sum(amount_base_minor::bigint), 0)::text from public.report_income_expense(pg_temp.ws('vector:idempotent_retry'), '2026-11-01', '2026-11-30') where kind = 'expense'), '500000', 'idempotent_retry: expense total');
select is((select count(*)::int from public.report_income_expense(pg_temp.ws('vector:idempotent_retry'), '2026-11-01', '2026-11-30') where amount_base_minor <> '0'), 1, 'idempotent_retry: number of categories with activity');
select is((select amount_base_minor from public.report_income_expense(pg_temp.ws('vector:idempotent_retry'), '2026-11-01', '2026-11-30') where account_name = 'Food & groceries'), '500000', 'idempotent_retry: category Food & groceries');
select is((select balance_minor from public.account_balances(pg_temp.ws('vector:idempotent_retry')) where name = 'Cash'), '9500000', 'idempotent_retry: balance Cash');
select is((select count(*)::int from public.journal_entries where workspace_id = pg_temp.ws('vector:idempotent_retry')), 2, 'idempotent_retry: entry count');
select is((select coalesce(sum(base_balance_minor::bigint), 0)::text from public.account_balances(pg_temp.ws('vector:idempotent_retry'))), '0', 'idempotent_retry: trial balance is zero');

-- ===== rejected_entries: Invalid entries are rejected with SQLSTATE 22023 and change nothing.
select ok(public.create_workspace('vector:rejected_entries') is not null, 'rejected_entries: workspace created');
insert into public.ledger_accounts (workspace_id, kind, subtype, name, currency, is_spendable) values (pg_temp.ws('vector:rejected_entries'), 'asset', 'cash', 'Cash', 'TZS', true);
insert into public.ledger_accounts (workspace_id, kind, subtype, name, currency, is_spendable) values (pg_temp.ws('vector:rejected_entries'), 'asset', 'mobile_money', 'M-Pesa', 'TZS', true);
select ok(public.post_entry(jsonb_build_object(
    'workspace_id', pg_temp.ws('vector:rejected_entries'),
    'client_ref', '4421c06d-b586-4002-8a26-cf4542508f97',
    'entry_type', 'opening_balance',
    'entry_date', '2026-11-01',
    'lines', jsonb_build_array(
      jsonb_build_object('account_id', pg_temp.acct('vector:rejected_entries', 'Cash'), 'amount_minor', '10000000'),
      jsonb_build_object('account_id', pg_temp.acct('vector:rejected_entries', 'Opening balances'), 'amount_minor', '-10000000', 'currency', 'TZS')))) is not null, 'rejected_entries: posts open');
select throws_ok($sql$ select public.post_entry(jsonb_build_object(
    'workspace_id', pg_temp.ws('vector:rejected_entries'),
    'client_ref', '720c91f7-4aac-44b2-8309-2651651c17a1',
    'entry_type', 'expense',
    'entry_date', '2026-11-02',
    'lines', jsonb_build_array(
      jsonb_build_object('account_id', pg_temp.acct('vector:rejected_entries', 'Food & groceries'), 'amount_minor', '500000', 'currency', 'TZS'),
      jsonb_build_object('account_id', pg_temp.acct('vector:rejected_entries', 'Cash'), 'amount_minor', '-400000')))) $sql$, '22023', null, 'rejected_entries: rejects unbalanced');
select throws_ok($sql$ select public.post_entry(jsonb_build_object(
    'workspace_id', pg_temp.ws('vector:rejected_entries'),
    'client_ref', '37e17de9-862a-4279-8e8e-5c3ad3c932b8',
    'entry_type', 'transfer',
    'entry_date', '2026-11-02',
    'lines', jsonb_build_array(
      jsonb_build_object('account_id', pg_temp.acct('vector:rejected_entries', 'Cash'), 'amount_minor', '100000'),
      jsonb_build_object('account_id', pg_temp.acct('vector:rejected_entries', 'Salary'), 'amount_minor', '-100000', 'currency', 'TZS')))) $sql$, '22023', null, 'rejected_entries: rejects transfer_with_income');
select throws_ok($sql$ select public.post_entry(jsonb_build_object(
    'workspace_id', pg_temp.ws('vector:rejected_entries'),
    'client_ref', '5951b406-f867-42e2-8525-f919d7fcb22a',
    'entry_type', 'expense',
    'entry_date', '2026-11-02',
    'lines', jsonb_build_array(
      jsonb_build_object('account_id', pg_temp.acct('vector:rejected_entries', 'Food & groceries'), 'amount_minor', '100', 'currency', 'USD'),
      jsonb_build_object('account_id', pg_temp.acct('vector:rejected_entries', 'Cash'), 'amount_minor', '-100')))) $sql$, '22023', null, 'rejected_entries: rejects mixed_currency_expense');
select throws_ok($sql$ select public.post_entry(jsonb_build_object(
    'workspace_id', pg_temp.ws('vector:rejected_entries'),
    'client_ref', '01d5304e-8010-4677-893a-db25081c7a7c',
    'entry_type', 'expense',
    'entry_date', '2026-11-02',
    'lines', jsonb_build_array(
      jsonb_build_object('account_id', pg_temp.acct('vector:rejected_entries', 'Food & groceries'), 'amount_minor', '0', 'currency', 'TZS'),
      jsonb_build_object('account_id', pg_temp.acct('vector:rejected_entries', 'Cash'), 'amount_minor', '0')))) $sql$, '22023', null, 'rejected_entries: rejects zero_amount');
select throws_ok($sql$ select public.post_entry(jsonb_build_object(
    'workspace_id', pg_temp.ws('vector:rejected_entries'),
    'client_ref', '50e42e05-4d8f-4349-845b-ee0b06b29597',
    'entry_type', 'transfer',
    'entry_date', '2026-11-02',
    'lines', jsonb_build_array(
      jsonb_build_object('account_id', pg_temp.acct('vector:rejected_entries', 'Cash'), 'amount_minor', '100000'),
      jsonb_build_object('account_id', pg_temp.acct('vector:rejected_entries', 'FX clearing'), 'amount_minor', '-100000', 'currency', 'TZS')))) $sql$, '22023', null, 'rejected_entries: rejects direct_fx_clearing');
select throws_ok($sql$ select public.post_entry(jsonb_build_object(
    'workspace_id', pg_temp.ws('vector:rejected_entries'),
    'client_ref', 'bea39601-989e-4ed5-81c0-d7fe6b2b1f6e',
    'entry_type', 'transfer',
    'entry_date', '2026-11-02',
    'lines', jsonb_build_array(
      jsonb_build_object('account_id', '00000000-0000-0000-0000-000000000001'::uuid, 'amount_minor', '100000'),
      jsonb_build_object('account_id', pg_temp.acct('vector:rejected_entries', 'Cash'), 'amount_minor', '-100000')))) $sql$, '22023', null, 'rejected_entries: rejects unknown_account');
select throws_ok($sql$ select public.post_entry(jsonb_build_object(
    'workspace_id', pg_temp.ws('vector:rejected_entries'),
    'client_ref', 'e5cfa296-5d3d-4abc-8dc6-e8dfed25c7ab',
    'entry_type', 'expense',
    'entry_date', '2026-11-02',
    'lines', jsonb_build_array(
      jsonb_build_object('account_id', pg_temp.acct('vector:rejected_entries', 'Cash'), 'amount_minor', '-100000')))) $sql$, '22023', null, 'rejected_entries: rejects single_line');
select is((select coalesce(sum(amount_base_minor::bigint), 0)::text from public.report_income_expense(pg_temp.ws('vector:rejected_entries'), '2026-11-01', '2026-11-30') where kind = 'income'), '0', 'rejected_entries: income total');
select is((select coalesce(sum(amount_base_minor::bigint), 0)::text from public.report_income_expense(pg_temp.ws('vector:rejected_entries'), '2026-11-01', '2026-11-30') where kind = 'expense'), '0', 'rejected_entries: expense total');
select is((select count(*)::int from public.report_income_expense(pg_temp.ws('vector:rejected_entries'), '2026-11-01', '2026-11-30') where amount_base_minor <> '0'), 0, 'rejected_entries: number of categories with activity');
select is((select balance_minor from public.account_balances(pg_temp.ws('vector:rejected_entries')) where name = 'Cash'), '10000000', 'rejected_entries: balance Cash');
select is((select balance_minor from public.account_balances(pg_temp.ws('vector:rejected_entries')) where name = 'M-Pesa'), '0', 'rejected_entries: balance M-Pesa');
select is((select count(*)::int from public.journal_entries where workspace_id = pg_temp.ws('vector:rejected_entries')), 1, 'rejected_entries: entry count');
select is((select coalesce(sum(base_balance_minor::bigint), 0)::text from public.account_balances(pg_temp.ws('vector:rejected_entries'))), '0', 'rejected_entries: trial balance is zero');

select * from finish();
rollback;
