-- =============================================================================
-- Ledger RPCs: create_workspace, post_entry, void_entry, replace_entry,
-- reconcile_account. See docs/DATABASE.md §5 and docs/ARCHITECTURE.md §3–§4.
--
-- Pattern: the real work runs in private.* (security definer, fixed
-- search_path, explicit membership checks). The public.* functions are thin
-- security-invoker wrappers so only they are exposed through the API.
-- Payload contract: packages/contracts/schemas/post_entry.schema.json
-- =============================================================================

-- -----------------------------------------------------------------------------
-- create_workspace
-- -----------------------------------------------------------------------------
create function private.create_workspace(p_name text, p_base_currency text, p_timezone text)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  uid uuid := (select auth.uid());
  ws  uuid;
begin
  if uid is null then
    raise exception 'Not authenticated' using errcode = '28000';
  end if;
  if not exists (select 1 from public.currencies c where c.code = upper(p_base_currency)) then
    raise exception 'Unknown currency %', p_base_currency using errcode = '22023';
  end if;
  if not exists (select 1 from pg_catalog.pg_timezone_names t where t.name = p_timezone) then
    raise exception 'Unknown time zone %', p_timezone using errcode = '22023';
  end if;

  insert into public.workspaces (name, base_currency, timezone, created_by)
  values (trim(p_name), upper(p_base_currency), p_timezone, uid)
  returning id into ws;

  insert into public.workspace_members (workspace_id, user_id, role)
  values (ws, uid, 'owner');

  -- System accounts (never deletable).
  insert into public.ledger_accounts (workspace_id, kind, name, is_system, system_key) values
    (ws, 'equity',  'Opening balances',      true, 'opening_balances'),
    (ws, 'equity',  'FX clearing',           true, 'fx_clearing'),
    (ws, 'equity',  'Revaluation',           true, 'revaluation'),
    (ws, 'income',  'Uncategorised income',  true, 'uncategorised_income'),
    (ws, 'expense', 'Uncategorised expense', true, 'uncategorised_expense'),
    (ws, 'expense', 'Fees & charges',        true, 'fees');

  -- Default categories (PRD §4.6). Editable by owners/admins.
  insert into public.ledger_accounts (workspace_id, kind, name, is_essential) values
    (ws, 'income',  'Salary',                 false),
    (ws, 'income',  'Side income',            false),
    (ws, 'income',  'Other income',           false),
    (ws, 'expense', 'Food & groceries',       true),
    (ws, 'expense', 'Transport',              true),
    (ws, 'expense', 'Utilities',              true),
    (ws, 'expense', 'School fees',            true),
    (ws, 'expense', 'Health',                 true),
    (ws, 'expense', 'Household',              true),
    (ws, 'expense', 'Family support',         false),
    (ws, 'expense', 'Social & contributions', false),
    (ws, 'expense', 'Phone & data',           false),
    (ws, 'expense', 'Unrecovered costs',      false),
    (ws, 'expense', 'Other',                  false);

  return ws;
end;
$$;

-- -----------------------------------------------------------------------------
-- post_entry: validates a payload and writes one balanced journal entry.
-- Idempotent on (workspace_id, client_ref).
-- -----------------------------------------------------------------------------
create function private.post_entry(payload jsonb, p_supersedes uuid default null)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  uid        uuid := (select auth.uid());
  ws         uuid;
  cref       uuid;
  etype      public.entry_type;
  edate      date;
  existing   uuid;
  base_cur   char(3);
  base_exp   smallint;
  line       jsonb;
  pos        int := 0;
  acct       public.ledger_accounts;
  amt_text   text;
  cur        char(3);
  n_lines    int;
  n_al       int;
  n_inc      int;
  n_exp      int;   -- expense lines other than the fees account
  n_fee      int;
  n_cur      int;
  bad_eq     int;
  grp        record;
  rate       numeric;
  rate_text  text;
  cur_exp    smallint;
  base_sum   numeric;
  entry_rate numeric := null;
  sum_base_cur numeric;
  sum_foreign  numeric;
  new_id     uuid;
  clearing   uuid;
  next_line  int;
begin
  -- ---- envelope -------------------------------------------------------------
  if uid is null then
    raise exception 'Not authenticated' using errcode = '28000';
  end if;
  if payload is null or jsonb_typeof(payload) <> 'object' then
    raise exception 'Payload must be a JSON object' using errcode = '22023';
  end if;

  ws   := (payload ->> 'workspace_id')::uuid;
  cref := (payload ->> 'client_ref')::uuid;
  if ws is null or cref is null then
    raise exception 'workspace_id and client_ref are required' using errcode = '22023';
  end if;
  if not private.is_member(ws, 'member') then
    raise exception 'You do not have permission to record transactions in this workspace'
      using errcode = '42501';
  end if;

  -- Idempotency: a retried request returns the entry it already created.
  select e.id into existing from public.journal_entries e
   where e.workspace_id = ws and e.client_ref = cref;
  if existing is not null then
    return existing;
  end if;

  etype := (payload ->> 'entry_type')::public.entry_type;
  edate := (payload ->> 'entry_date')::date;
  if etype is null or edate is null then
    raise exception 'entry_type and entry_date are required' using errcode = '22023';
  end if;
  if edate < date '2000-01-01' or edate > current_date + 366 then
    raise exception 'entry_date % is out of range', edate using errcode = '22023';
  end if;

  if jsonb_typeof(payload -> 'lines') <> 'array' then
    raise exception 'lines must be an array' using errcode = '22023';
  end if;
  n_lines := jsonb_array_length(payload -> 'lines');
  if n_lines < 2 or n_lines > 100 then
    raise exception 'An entry needs between 2 and 100 lines' using errcode = '22023';
  end if;

  select w.base_currency, c.minor_unit into base_cur, base_exp
    from public.workspaces w join public.currencies c on c.code = w.base_currency
   where w.id = ws;

  -- ---- parse lines into a scratch table -----------------------------------------
  create temp table if not exists ff_lines (
    line_no           int primary key,
    account_id        uuid not null,
    kind              public.ledger_kind not null,
    subtype           public.account_subtype,
    system_key        text,
    currency          char(3) not null,
    amount_minor      bigint not null,
    base_amount_minor bigint,
    memo              text
  ) on commit drop;
  truncate pg_temp.ff_lines;

  for line in select value from jsonb_array_elements(payload -> 'lines')
  loop
    pos := pos + 1;

    amt_text := line ->> 'amount_minor';
    if amt_text is null or amt_text !~ '^-?[1-9][0-9]{0,15}$' then
      raise exception 'Line %: amount_minor must be a non-zero integer string', pos
        using errcode = '22023';
    end if;

    select * into acct from public.ledger_accounts a
     where a.id = (line ->> 'account_id')::uuid and a.workspace_id = ws;
    if acct.id is null or not private.can_see_account(acct.id) then
      raise exception 'Line %: account not found in this workspace', pos using errcode = '22023';
    end if;
    if acct.archived_at is not null then
      raise exception 'Line %: account "%" is archived', pos, acct.name using errcode = '22023';
    end if;
    if acct.system_key = 'fx_clearing' then
      raise exception 'Line %: FX clearing lines are added automatically', pos using errcode = '22023';
    end if;

    if acct.currency is not null then
      if line ? 'currency' and upper(line ->> 'currency') <> acct.currency then
        raise exception 'Line %: currency must be % for account "%"', pos, acct.currency, acct.name
          using errcode = '22023';
      end if;
      cur := acct.currency;
    else
      cur := upper(line ->> 'currency');
      if cur is null or not exists (select 1 from public.currencies c where c.code = cur) then
        raise exception 'Line %: a valid currency is required for category "%"', pos, acct.name
          using errcode = '22023';
      end if;
    end if;

    insert into pg_temp.ff_lines (line_no, account_id, kind, subtype, system_key, currency, amount_minor, memo)
    values (pos, acct.id, acct.kind, acct.subtype, acct.system_key, cur, amt_text::bigint,
            nullif(left(line ->> 'memo', 200), ''));
  end loop;

  -- ---- shape rules per entry type (I5, I6) --------------------------------------
  select
    count(*) filter (where kind in ('asset', 'liability')),
    count(*) filter (where kind = 'income'),
    count(*) filter (where kind = 'expense' and system_key is distinct from 'fees'),
    count(*) filter (where system_key = 'fees'),
    count(distinct currency),
    count(*) filter (where kind = 'equity' and not (
      (etype = 'opening_balance' and system_key = 'opening_balances')
      or (etype = 'valuation' and system_key = 'revaluation')))
  into n_al, n_inc, n_exp, n_fee, n_cur, bad_eq
  from pg_temp.ff_lines;

  if bad_eq > 0 then
    raise exception 'This entry type cannot post to that system account' using errcode = '22023';
  end if;
  if etype <> 'exchange' and n_cur > 1 then
    raise exception 'Only exchange entries may mix currencies' using errcode = '22023';
  end if;

  case etype
    when 'income' then
      if n_inc < 1 or n_al < 1 or n_exp > 0 then
        raise exception 'An income entry needs an account and at least one income category (fees allowed)'
          using errcode = '22023';
      end if;
    when 'expense' then
      if (n_exp + n_fee) < 1 or n_al < 1 or n_inc > 0 then
        raise exception 'An expense entry needs an account and at least one expense category'
          using errcode = '22023';
      end if;
    when 'transfer' then
      if n_al < 2 or n_inc > 0 or n_exp > 0 then
        raise exception 'A transfer moves money between accounts only (an optional fee is allowed)'
          using errcode = '22023';
      end if;
    when 'exchange' then
      if n_al < 2 or n_inc > 0 or n_exp > 0 or n_cur <> 2 then
        raise exception 'An exchange moves money between accounts in exactly two currencies'
          using errcode = '22023';
      end if;
    when 'opening_balance' then
      if n_al < 1 or n_inc > 0 or n_exp > 0 or n_fee > 0 then
        raise exception 'An opening balance posts accounts against Opening balances only'
          using errcode = '22023';
      end if;
    when 'adjustment' then
      if n_al <> 1 or exists (
        select 1 from pg_temp.ff_lines
         where kind not in ('asset', 'liability')
           and system_key is distinct from 'uncategorised_income'
           and system_key is distinct from 'uncategorised_expense')
      then
        raise exception 'An adjustment posts one account against an uncategorised category'
          using errcode = '22023';
      end if;
    when 'debt_payment' then
      if n_al < 2 or n_inc > 0 or not exists (
        select 1 from pg_temp.ff_lines where subtype in ('loan', 'credit', 'payable', 'receivable'))
      then
        raise exception 'A debt payment needs a loan, credit, payable or receivable account'
          using errcode = '22023';
      end if;
    when 'valuation' then
      if n_al < 1 or n_inc > 0 or n_exp > 0 or n_fee > 0 then
        raise exception 'A valuation posts asset accounts against Revaluation only'
          using errcode = '22023';
      end if;
    when 'write_off' then
      if n_inc > 0 or (n_exp + n_fee) < 1
         or not exists (select 1 from pg_temp.ff_lines where subtype = 'receivable') then
        raise exception 'A write-off moves a receivable to an expense category'
          using errcode = '22023';
      end if;
  end case;

  -- ---- balance per currency (I1, friendly message before the deferred check) ----
  if etype <> 'exchange' then
    if exists (select 1 from pg_temp.ff_lines group by currency having sum(amount_minor) <> 0) then
      raise exception 'Lines do not balance: debits must equal credits' using errcode = '22023';
    end if;
  else
    if exists (select 1 from pg_temp.ff_lines group by currency having sum(amount_minor) = 0)
       or (select count(distinct sign(s)) from (
             select sum(amount_minor) s from pg_temp.ff_lines group by currency) t) <> 2
    then
      raise exception 'An exchange must move value out of one currency and into the other'
        using errcode = '22023';
    end if;
  end if;

  -- ---- base-currency amounts (ADR-6) --------------------------------------------
  update pg_temp.ff_lines set base_amount_minor = amount_minor where currency = base_cur;

  for grp in
    select currency, sum(amount_minor) as total
      from pg_temp.ff_lines where currency <> base_cur group by currency
  loop
    select c.minor_unit into cur_exp from public.currencies c where c.code = grp.currency;

    if etype = 'exchange' and n_cur = 2
       and exists (select 1 from pg_temp.ff_lines where currency = base_cur) then
      -- Base currency is one side: the implied rate comes from the entry itself,
      -- so the foreign side converts to exactly the base side (no FX gain/loss).
      select sum(amount_minor) into sum_base_cur from pg_temp.ff_lines where currency = base_cur;
      sum_foreign := grp.total;
      update pg_temp.ff_lines
         set base_amount_minor = private.round_half_even(amount_minor::numeric * (-sum_base_cur) / sum_foreign)
       where currency = grp.currency;
      base_sum := -sum_base_cur;
      entry_rate := ((-sum_base_cur) / power(10::numeric, base_exp))
                  / (sum_foreign / power(10::numeric, cur_exp));
    else
      rate_text := payload -> 'fx_rates' ->> grp.currency;
      if rate_text is not null then
        if rate_text !~ '^[0-9]+(\.[0-9]{1,12})?$' or rate_text::numeric <= 0 then
          raise exception 'fx_rates.% must be a positive decimal string', grp.currency
            using errcode = '22023';
        end if;
        rate := rate_text::numeric;
      else
        select r.rate into rate
          from public.fx_rates r
         where r.from_currency = grp.currency and r.to_currency = base_cur
           and r.rate_date <= edate
           and (r.workspace_id = ws or r.workspace_id is null)
         order by r.rate_date desc, (r.workspace_id is null) asc
         limit 1;
        if rate is null then
          raise exception 'No exchange rate from % to % on or before %', grp.currency, base_cur, edate
            using errcode = '22023';
        end if;
      end if;

      update pg_temp.ff_lines
         set base_amount_minor = private.convert_minor(amount_minor, rate, cur_exp, base_exp)
       where currency = grp.currency;
      -- A balanced single-currency group must also balance in base currency.
      base_sum := case when etype = 'exchange' then null else 0 end;
      entry_rate := coalesce(entry_rate, rate);
    end if;

    -- Put any rounding residual on the largest line (lowest line_no on ties).
    if base_sum is not null then
      update pg_temp.ff_lines l
         set base_amount_minor = l.base_amount_minor
                               + (base_sum - (select sum(x.base_amount_minor) from pg_temp.ff_lines x
                                               where x.currency = grp.currency))::bigint
       where l.line_no = (select x.line_no from pg_temp.ff_lines x
                           where x.currency = grp.currency
                           order by abs(x.amount_minor) desc, x.line_no asc
                           limit 1);
    end if;
  end loop;

  -- ---- exchange: add FX clearing lines so each currency balances ---------------
  if etype = 'exchange' then
    select a.id into clearing from public.ledger_accounts a
     where a.workspace_id = ws and a.system_key = 'fx_clearing';
    select max(line_no) into next_line from pg_temp.ff_lines;

    for grp in
      select currency, sum(amount_minor) as total, sum(base_amount_minor) as base_total
        from pg_temp.ff_lines group by currency order by currency
    loop
      next_line := next_line + 1;
      insert into pg_temp.ff_lines (line_no, account_id, kind, system_key, currency, amount_minor, base_amount_minor)
      values (next_line, clearing, 'equity', 'fx_clearing', grp.currency, -grp.total, -grp.base_total);
    end loop;
  end if;

  -- ---- write ---------------------------------------------------------------------
  insert into public.journal_entries (
    workspace_id, entry_type, entry_date, description, payee, notes,
    supersedes_id, fx_rate, client_ref, created_by)
  values (
    ws, etype, edate,
    nullif(left(trim(payload ->> 'description'), 200), ''),
    nullif(left(trim(payload ->> 'payee'), 120), ''),
    nullif(left(payload ->> 'notes', 2000), ''),
    p_supersedes,
    case when entry_rate is null then null else round(entry_rate, 12) end,
    cref, uid)
  returning id into new_id;

  insert into public.postings (entry_id, workspace_id, account_id, amount_minor, currency,
                               base_amount_minor, line_no, memo)
  select new_id, ws, account_id, amount_minor, currency, base_amount_minor, line_no, memo
    from pg_temp.ff_lines
   order by line_no;

  return new_id;
end;
$$;

-- -----------------------------------------------------------------------------
-- void_entry: posted → voided. Members may void their own entries;
-- owners/admins may void any.
-- -----------------------------------------------------------------------------
create function private.void_entry(p_entry uuid, p_reason text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  uid  uuid := (select auth.uid());
  e    public.journal_entries;
  v_role public.member_role;
begin
  if uid is null then
    raise exception 'Not authenticated' using errcode = '28000';
  end if;

  select * into e from public.journal_entries where id = p_entry;
  if e.id is null or not private.can_see_entry(e.id) then
    raise exception 'Entry not found' using errcode = 'P0002';
  end if;

  v_role := private.member_role(e.workspace_id);
  if v_role is null or v_role = 'viewer' then
    raise exception 'You do not have permission to void entries' using errcode = '42501';
  end if;
  if v_role = 'member' and e.created_by is distinct from uid then
    raise exception 'Members can only void entries they created' using errcode = '42501';
  end if;
  if e.status = 'voided' then
    raise exception 'Entry is already voided' using errcode = '22023';
  end if;
  if p_reason is null or length(trim(p_reason)) = 0 then
    raise exception 'A reason is required to void an entry' using errcode = '22023';
  end if;

  update public.journal_entries
     set status = 'voided',
         void_reason = left(trim(p_reason), 500),
         voided_by = uid,
         voided_at = now()
   where id = p_entry;
end;
$$;

-- -----------------------------------------------------------------------------
-- replace_entry: void the original and post the corrected entry, atomically.
-- -----------------------------------------------------------------------------
create function private.replace_entry(p_entry uuid, payload jsonb)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  e        public.journal_entries;
  existing uuid;
begin
  select * into e from public.journal_entries where id = p_entry;
  if e.id is null or not private.can_see_entry(e.id) then
    raise exception 'Entry not found' using errcode = 'P0002';
  end if;
  if (payload ->> 'workspace_id')::uuid is distinct from e.workspace_id then
    raise exception 'The replacement must be in the same workspace' using errcode = '22023';
  end if;

  -- Idempotent retry: the replacement was already posted.
  select j.id into existing from public.journal_entries j
   where j.workspace_id = e.workspace_id and j.client_ref = (payload ->> 'client_ref')::uuid;
  if existing is not null then
    return existing;
  end if;

  perform private.void_entry(p_entry, coalesce(nullif(trim(payload ->> 'void_reason'), ''), 'Replaced'));
  return private.post_entry(payload - 'void_reason', p_entry);
end;
$$;

-- -----------------------------------------------------------------------------
-- reconcile_account: bring an account to its real balance with a visible
-- adjustment entry. actual_minor uses the natural sign (a debt of 50,000 is
-- "5000000", positive). Returns null when nothing needed adjusting.
-- -----------------------------------------------------------------------------
create function private.reconcile_account(
  p_account uuid, p_actual_minor text, p_as_of date, p_client_ref uuid)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  acct     public.ledger_accounts;
  existing uuid;
  current_bal bigint;
  target   bigint;
  diff     bigint;
  other    uuid;
begin
  select * into acct from public.ledger_accounts where id = p_account;
  if acct.id is null or not private.can_see_account(acct.id) then
    raise exception 'Account not found' using errcode = 'P0002';
  end if;
  if not private.is_member(acct.workspace_id, 'member') then
    raise exception 'You do not have permission to reconcile accounts' using errcode = '42501';
  end if;
  if acct.kind not in ('asset', 'liability') then
    raise exception 'Only asset and liability accounts can be reconciled' using errcode = '22023';
  end if;
  if p_actual_minor is null or p_actual_minor !~ '^-?[0-9]{1,16}$' then
    raise exception 'actual_minor must be an integer string' using errcode = '22023';
  end if;
  if p_as_of is null or p_client_ref is null then
    raise exception 'as_of and client_ref are required' using errcode = '22023';
  end if;

  select j.id into existing from public.journal_entries j
   where j.workspace_id = acct.workspace_id and j.client_ref = p_client_ref;
  if existing is not null then
    return existing;
  end if;

  select coalesce(sum(p.amount_minor), 0) into current_bal
    from public.postings p
    join public.journal_entries j on j.id = p.entry_id
   where p.account_id = acct.id and j.status = 'posted' and j.entry_date <= p_as_of;

  target := case when acct.kind = 'asset' then p_actual_minor::bigint else -(p_actual_minor::bigint) end;
  diff := target - current_bal;
  if diff = 0 then
    return null;
  end if;

  select a.id into other from public.ledger_accounts a
   where a.workspace_id = acct.workspace_id
     and a.system_key = case when diff > 0 then 'uncategorised_income' else 'uncategorised_expense' end;

  return private.post_entry(jsonb_build_object(
    'workspace_id', acct.workspace_id,
    'client_ref',   p_client_ref,
    'entry_type',   'adjustment',
    'entry_date',   p_as_of,
    'description',  'Balance reconciliation',
    'lines', jsonb_build_array(
      jsonb_build_object('account_id', acct.id, 'amount_minor', diff::text),
      jsonb_build_object('account_id', other, 'amount_minor', (-diff)::text, 'currency', acct.currency)
    )
  ));
end;
$$;

-- -----------------------------------------------------------------------------
-- Public API wrappers (security invoker).
-- -----------------------------------------------------------------------------
create function public.create_workspace(
  name text, base_currency text default 'TZS', timezone text default 'Africa/Dar_es_Salaam')
returns uuid
language sql
security invoker
set search_path = ''
as $$ select private.create_workspace(name, base_currency, timezone); $$;

create function public.post_entry(payload jsonb)
returns uuid
language sql
security invoker
set search_path = ''
as $$ select private.post_entry(payload, null); $$;

create function public.void_entry(entry_id uuid, reason text)
returns void
language sql
security invoker
set search_path = ''
as $$ select private.void_entry(entry_id, reason); $$;

create function public.replace_entry(entry_id uuid, payload jsonb)
returns uuid
language sql
security invoker
set search_path = ''
as $$ select private.replace_entry(entry_id, payload); $$;

create function public.reconcile_account(
  account_id uuid, actual_minor text, as_of date, client_ref uuid)
returns uuid
language sql
security invoker
set search_path = ''
as $$ select private.reconcile_account(account_id, actual_minor, as_of, client_ref); $$;

-- Grants: authenticated only.
revoke all on function private.create_workspace(text, text, text) from public, anon;
revoke all on function private.post_entry(jsonb, uuid) from public, anon;
revoke all on function private.void_entry(uuid, text) from public, anon;
revoke all on function private.replace_entry(uuid, jsonb) from public, anon;
revoke all on function private.reconcile_account(uuid, text, date, uuid) from public, anon;
grant execute on function private.create_workspace(text, text, text) to authenticated;
grant execute on function private.post_entry(jsonb, uuid) to authenticated;
grant execute on function private.void_entry(uuid, text) to authenticated;
grant execute on function private.replace_entry(uuid, jsonb) to authenticated;
grant execute on function private.reconcile_account(uuid, text, date, uuid) to authenticated;

revoke all on function public.create_workspace(text, text, text) from public, anon;
revoke all on function public.post_entry(jsonb) from public, anon;
revoke all on function public.void_entry(uuid, text) from public, anon;
revoke all on function public.replace_entry(uuid, jsonb) from public, anon;
revoke all on function public.reconcile_account(uuid, text, date, uuid) from public, anon;
grant execute on function public.create_workspace(text, text, text) to authenticated;
grant execute on function public.post_entry(jsonb) to authenticated;
grant execute on function public.void_entry(uuid, text) to authenticated;
grant execute on function public.replace_entry(uuid, jsonb) to authenticated;
grant execute on function public.reconcile_account(uuid, text, date, uuid) to authenticated;
