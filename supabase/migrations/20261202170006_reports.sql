-- =============================================================================
-- Balances and reports. See docs/DATABASE.md §6.
--
-- Money is returned as TEXT (integer minor units) so JSON never rounds it.
--
-- Visibility rule:
--   * account_balances / report_cash_flow are ACCOUNT-level: they sum every
--     posted posting on accounts the caller can see, so a shared account's
--     balance is always complete (even when money moved to a private account
--     the caller cannot see).
--   * report_income_expense is ENTRY-level and runs as the caller (RLS), so
--     entries touching a private account the caller cannot see are excluded.
-- Income/expense are computed ONLY from postings on income/expense accounts,
-- never from entry_type (docs/DATABASE.md §4 reporting rule).
-- =============================================================================

-- -----------------------------------------------------------------------------
-- account_balances(workspace_id)
-- -----------------------------------------------------------------------------
create function private.account_balances(p_workspace uuid)
returns table (
  account_id         uuid,
  name               text,
  kind               public.ledger_kind,
  subtype            public.account_subtype,
  currency           char(3),
  is_spendable       boolean,
  archived           boolean,
  balance_minor      text,
  base_balance_minor text
)
language sql
stable
security definer
set search_path = ''
as $$
  select
    a.id,
    a.name,
    a.kind,
    a.subtype,
    a.currency,
    a.is_spendable,
    a.archived_at is not null,
    -- Native balance only makes sense for single-currency accounts.
    case when a.currency is null then null
         else coalesce(sum(p.amount_minor) filter (where j.status = 'posted'), 0)::text end,
    coalesce(sum(p.base_amount_minor) filter (where j.status = 'posted'), 0)::text
  from public.ledger_accounts a
  left join public.postings p on p.account_id = a.id
  left join public.journal_entries j on j.id = p.entry_id
  where a.workspace_id = p_workspace
    and private.is_member(p_workspace, 'viewer')
    and private.can_see_account(a.id)
  group by a.id
  order by a.kind, a.name;
$$;

-- -----------------------------------------------------------------------------
-- report_income_expense(workspace_id, from, to): monthly totals per category,
-- in base currency, shown as positive amounts for both income and expense.
-- -----------------------------------------------------------------------------
create function public.report_income_expense(workspace_id uuid, date_from date, date_to date)
returns table (
  period_start      date,
  account_id        uuid,
  account_name      text,
  parent_id         uuid,
  kind              public.ledger_kind,
  amount_base_minor text
)
language sql
stable
security invoker
set search_path = ''
as $$
  select
    date_trunc('month', j.entry_date)::date,
    a.id,
    a.name,
    a.parent_id,
    a.kind,
    (case when a.kind = 'income' then -sum(p.base_amount_minor)
          else sum(p.base_amount_minor) end)::text
  from public.postings p
  join public.journal_entries j on j.id = p.entry_id
  join public.ledger_accounts a on a.id = p.account_id
  where p.workspace_id = report_income_expense.workspace_id
    and j.status = 'posted'
    and j.entry_date between date_from and date_to
    and a.kind in ('income', 'expense')
  group by 1, a.id, a.name, a.parent_id, a.kind
  order by 1, a.kind, a.name;
$$;

-- -----------------------------------------------------------------------------
-- report_cash_flow(workspace_id, from, to): per spendable account,
-- opening + inflow − outflow = closing (native and base currency).
-- Transfers between two spendable accounts appear as an outflow on one and an
-- inflow on the other; they net to zero across the workspace.
-- -----------------------------------------------------------------------------
create function private.report_cash_flow(p_workspace uuid, p_from date, p_to date)
returns table (
  account_id          uuid,
  name                text,
  currency            char(3),
  opening_minor       text,
  inflow_minor        text,
  outflow_minor       text,
  closing_minor       text,
  opening_base_minor  text,
  inflow_base_minor   text,
  outflow_base_minor  text,
  closing_base_minor  text
)
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if p_from is null or p_to is null or p_from > p_to then
    raise exception 'date_from must be on or before date_to' using errcode = '22023';
  end if;

  return query
  with flows as (
    select
      p.account_id,
      sum(p.amount_minor)      filter (where j.entry_date < p_from)                        as opening,
      sum(p.amount_minor)      filter (where j.entry_date between p_from and p_to and p.amount_minor > 0) as inflow,
      -sum(p.amount_minor)     filter (where j.entry_date between p_from and p_to and p.amount_minor < 0) as outflow,
      sum(p.base_amount_minor) filter (where j.entry_date < p_from)                        as opening_b,
      sum(p.base_amount_minor) filter (where j.entry_date between p_from and p_to and p.amount_minor > 0) as inflow_b,
      -sum(p.base_amount_minor) filter (where j.entry_date between p_from and p_to and p.amount_minor < 0) as outflow_b
    from public.postings p
    join public.journal_entries j on j.id = p.entry_id
    where p.workspace_id = p_workspace
      and j.status = 'posted'
      and j.entry_date <= p_to
    group by p.account_id
  )
  select
    a.id, a.name, a.currency,
    coalesce(f.opening, 0)::text,
    coalesce(f.inflow, 0)::text,
    coalesce(f.outflow, 0)::text,
    (coalesce(f.opening, 0) + coalesce(f.inflow, 0) - coalesce(f.outflow, 0))::text,
    coalesce(f.opening_b, 0)::text,
    coalesce(f.inflow_b, 0)::text,
    coalesce(f.outflow_b, 0)::text,
    (coalesce(f.opening_b, 0) + coalesce(f.inflow_b, 0) - coalesce(f.outflow_b, 0))::text
  from public.ledger_accounts a
  left join flows f on f.account_id = a.id
  where a.workspace_id = p_workspace
    and a.is_spendable
    and private.is_member(p_workspace, 'viewer')
    and private.can_see_account(a.id)
  order by a.name;
end;
$$;

-- -----------------------------------------------------------------------------
-- Public wrappers
-- -----------------------------------------------------------------------------
create function public.account_balances(workspace_id uuid)
returns table (
  account_id uuid, name text, kind public.ledger_kind, subtype public.account_subtype,
  currency char(3), is_spendable boolean, archived boolean,
  balance_minor text, base_balance_minor text
)
language sql
stable
security invoker
set search_path = ''
as $$ select * from private.account_balances(workspace_id); $$;

create function public.report_cash_flow(workspace_id uuid, date_from date, date_to date)
returns table (
  account_id uuid, name text, currency char(3),
  opening_minor text, inflow_minor text, outflow_minor text, closing_minor text,
  opening_base_minor text, inflow_base_minor text, outflow_base_minor text, closing_base_minor text
)
language sql
stable
security invoker
set search_path = ''
as $$ select * from private.report_cash_flow(workspace_id, date_from, date_to); $$;

revoke all on function private.account_balances(uuid) from public, anon;
revoke all on function private.report_cash_flow(uuid, date, date) from public, anon;
grant execute on function private.account_balances(uuid) to authenticated;
grant execute on function private.report_cash_flow(uuid, date, date) to authenticated;

revoke all on function public.account_balances(uuid) from public, anon;
revoke all on function public.report_income_expense(uuid, date, date) from public, anon;
revoke all on function public.report_cash_flow(uuid, date, date) from public, anon;
grant execute on function public.account_balances(uuid) to authenticated;
grant execute on function public.report_income_expense(uuid, date, date) to authenticated;
grant execute on function public.report_cash_flow(uuid, date, date) to authenticated;
