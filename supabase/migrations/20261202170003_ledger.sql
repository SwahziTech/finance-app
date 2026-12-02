-- =============================================================================
-- Ledger: ledger_accounts, journal_entries, postings, fx_rates.
-- Invariants I1–I4, I7, I8, I10 from docs/DATABASE.md §4 live here.
-- Clients cannot write journal_entries/postings directly: writes go through
-- the RPCs in the next migration (ADR-4).
-- =============================================================================

-- -----------------------------------------------------------------------------
-- ledger_accounts: user accounts (asset/liability), categories (income/expense)
-- and system accounts (equity + a few fixed categories).
-- -----------------------------------------------------------------------------
create table public.ledger_accounts (
  id             uuid primary key default gen_random_uuid(),
  workspace_id   uuid not null references public.workspaces (id) on delete cascade,
  kind           public.ledger_kind not null,
  subtype        public.account_subtype,
  name           text not null check (length(trim(name)) between 1 and 80),
  currency       char(3) references public.currencies (code),
  parent_id      uuid,
  holder_user_id uuid references auth.users (id) on delete set null,
  visibility     public.visibility not null default 'shared',
  is_spendable   boolean not null default false,
  is_essential   boolean not null default false,
  provider       text check (provider is null or length(provider) <= 60),
  is_system      boolean not null default false,
  system_key     text check (system_key in (
                   'opening_balances', 'fx_clearing', 'revaluation',
                   'uncategorised_income', 'uncategorised_expense', 'fees')),
  archived_at    timestamptz,
  created_by     uuid references auth.users (id) on delete set null default auth.uid(),
  created_at     timestamptz not null default now(),
  updated_at     timestamptz not null default now(),

  unique (workspace_id, id),
  unique (workspace_id, system_key),
  foreign key (workspace_id, parent_id) references public.ledger_accounts (workspace_id, id),

  -- Asset/liability accounts hold one currency and have a subtype; categories
  -- and equity accounts are currency-neutral (any currency may post to them).
  constraint ledger_accounts_currency_matches_kind
    check ((kind in ('asset', 'liability')) = (currency is not null)),
  constraint ledger_accounts_subtype_matches_kind
    check ((kind in ('asset', 'liability')) = (subtype is not null)),
  constraint ledger_accounts_spendable_is_asset
    check (not is_spendable or kind = 'asset'),
  constraint ledger_accounts_essential_is_expense
    check (not is_essential or kind = 'expense'),
  constraint ledger_accounts_private_needs_holder
    check (visibility = 'shared' or holder_user_id is not null),
  constraint ledger_accounts_system_key_iff_system
    check ((system_key is not null) = is_system)
);

create unique index ledger_accounts_unique_active_name
  on public.ledger_accounts (
    workspace_id, kind,
    coalesce(parent_id, '00000000-0000-0000-0000-000000000000'::uuid),
    lower(trim(name))
  )
  where archived_at is null;

create index ledger_accounts_workspace_kind_idx on public.ledger_accounts (workspace_id, kind);

create trigger ledger_accounts_set_updated_at
  before update on public.ledger_accounts
  for each row execute function private.set_updated_at();

-- Structural rules for accounts that a CHECK constraint cannot express.
create function private.validate_ledger_account()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  parent public.ledger_accounts;
begin
  if tg_op = 'UPDATE' then
    if new.workspace_id <> old.workspace_id or new.kind <> old.kind
       or new.currency is distinct from old.currency
       or new.is_system <> old.is_system or new.system_key is distinct from old.system_key then
      raise exception 'An account''s workspace, kind, currency and system flags cannot change'
        using errcode = 'check_violation';
    end if;
    if old.is_system and new.archived_at is not null then
      raise exception 'System accounts cannot be archived' using errcode = 'check_violation';
    end if;
  end if;

  -- Categories: max two levels, parent of the same kind.
  if new.parent_id is not null then
    select * into parent from public.ledger_accounts where id = new.parent_id;
    if parent.kind <> new.kind then
      raise exception 'A parent account must have the same kind' using errcode = 'check_violation';
    end if;
    if parent.parent_id is not null then
      raise exception 'Account hierarchy is limited to two levels' using errcode = 'check_violation';
    end if;
    if new.kind not in ('income', 'expense') then
      raise exception 'Only categories can have a parent' using errcode = 'check_violation';
    end if;
  end if;

  -- The holder must belong to the workspace.
  if new.holder_user_id is not null and not exists (
    select 1 from public.workspace_members m
    where m.workspace_id = new.workspace_id and m.user_id = new.holder_user_id
  ) then
    raise exception 'The account holder must be a member of the workspace'
      using errcode = 'foreign_key_violation';
  end if;

  return new;
end;
$$;

create trigger ledger_accounts_validate
  before insert or update on public.ledger_accounts
  for each row execute function private.validate_ledger_account();

-- System accounts can never be deleted (workspace cascade excepted).
create function private.protect_system_accounts()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if old.is_system and exists (select 1 from public.workspaces w where w.id = old.workspace_id) then
    raise exception 'System accounts cannot be deleted' using errcode = 'check_violation';
  end if;
  return old;
end;
$$;

create trigger ledger_accounts_protect_system
  before delete on public.ledger_accounts
  for each row execute function private.protect_system_accounts();

-- -----------------------------------------------------------------------------
-- journal_entries
-- -----------------------------------------------------------------------------
create table public.journal_entries (
  id            uuid primary key default gen_random_uuid(),
  workspace_id  uuid not null references public.workspaces (id) on delete cascade,
  entry_type    public.entry_type not null,
  entry_date    date not null,
  description   text check (description is null or length(description) <= 200),
  payee         text check (payee is null or length(payee) <= 120),
  notes         text check (notes is null or length(notes) <= 2000),
  status        public.entry_status not null default 'posted',
  supersedes_id uuid,
  void_reason   text check (void_reason is null or length(trim(void_reason)) between 1 and 500),
  voided_by     uuid references auth.users (id) on delete set null,
  voided_at     timestamptz,
  fx_rate       numeric(28, 12) check (fx_rate is null or fx_rate > 0),
  client_ref    uuid not null,
  created_by    uuid references auth.users (id) on delete set null,
  created_at    timestamptz not null default now(),

  unique (workspace_id, id),
  unique (workspace_id, client_ref),
  foreign key (workspace_id, supersedes_id) references public.journal_entries (workspace_id, id),

  constraint journal_entries_void_fields
    check ((status = 'voided') = (void_reason is not null and voided_at is not null))
);

create index journal_entries_workspace_date_idx
  on public.journal_entries (workspace_id, entry_date desc)
  where status = 'posted';

-- -----------------------------------------------------------------------------
-- postings
-- Sign convention: debit positive, credit negative.
-- -----------------------------------------------------------------------------
create table public.postings (
  id                uuid primary key default gen_random_uuid(),
  entry_id          uuid not null,
  workspace_id      uuid not null references public.workspaces (id) on delete cascade,
  account_id        uuid not null,
  amount_minor      bigint not null,
  currency          char(3) not null references public.currencies (code),
  base_amount_minor bigint not null,
  line_no           smallint not null check (line_no >= 1),
  memo              text check (memo is null or length(memo) <= 200),

  unique (entry_id, line_no),
  foreign key (workspace_id, entry_id)
    references public.journal_entries (workspace_id, id) on delete cascade,
  foreign key (workspace_id, account_id)
    references public.ledger_accounts (workspace_id, id),

  -- I10: amounts are non-zero and within a sane bound (±10^15 minor units).
  constraint postings_amount_nonzero check (amount_minor <> 0),
  constraint postings_amount_bounded check (abs(amount_minor) <= 1000000000000000),
  constraint postings_base_sign
    check (base_amount_minor = 0 or sign(base_amount_minor) = sign(amount_minor))
);

create index postings_account_entry_idx on public.postings (account_id, entry_id);
create index postings_workspace_account_idx on public.postings (workspace_id, account_id);

-- I3 + I8: posting currency matches the account; no postings to archived accounts.
create function private.validate_posting()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  acct public.ledger_accounts;
begin
  select * into acct from public.ledger_accounts where id = new.account_id;

  if acct.currency is not null and acct.currency <> new.currency then
    raise exception 'Posting currency % does not match account currency %', new.currency, acct.currency
      using errcode = 'check_violation';
  end if;

  if acct.archived_at is not null then
    raise exception 'Cannot post to an archived account' using errcode = 'check_violation';
  end if;

  return new;
end;
$$;

create trigger postings_validate
  before insert on public.postings
  for each row execute function private.validate_posting();

-- I1 + I2: at commit, every entry balances per currency (and in base currency)
-- and has at least two postings. Deferred so all lines insert first.
create function private.check_entry_balanced()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  target uuid := coalesce(new.entry_id, old.entry_id);
  bad_currency char(3);
  line_count int;
  base_total numeric;
begin
  -- Entry deleted in the same transaction (workspace cascade): nothing to check.
  if not exists (select 1 from public.journal_entries where id = target) then
    return null;
  end if;

  select count(*), coalesce(sum(base_amount_minor), 0)
    into line_count, base_total
    from public.postings where entry_id = target;

  if line_count < 2 then
    raise exception 'Journal entry % must have at least two postings', target
      using errcode = 'check_violation';
  end if;

  select currency into bad_currency
    from public.postings
    where entry_id = target
    group by currency
    having sum(amount_minor) <> 0
    limit 1;

  if bad_currency is not null then
    raise exception 'Journal entry % does not balance in %', target, bad_currency
      using errcode = 'check_violation';
  end if;

  if base_total <> 0 then
    raise exception 'Journal entry % does not balance in base currency', target
      using errcode = 'check_violation';
  end if;

  return null;
end;
$$;

create constraint trigger postings_entry_balanced
  after insert or update or delete on public.postings
  deferrable initially deferred
  for each row execute function private.check_entry_balanced();

-- I7: postings are append-only. Deletes are only allowed when the whole
-- workspace is being removed (flag set by a privileged RPC, Phase 2).
create function private.block_posting_changes()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if tg_op = 'DELETE' and current_setting('app.allow_ledger_delete', true) = 'on' then
    return old;
  end if;
  raise exception 'Postings are immutable; void and replace the entry instead'
    using errcode = 'check_violation';
end;
$$;

create trigger postings_immutable
  before update or delete on public.postings
  for each row execute function private.block_posting_changes();

-- I7: journal entries change only by voiding (posted → voided), nothing else.
create function private.guard_journal_entry_changes()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if tg_op = 'DELETE' then
    if current_setting('app.allow_ledger_delete', true) = 'on' then
      return old;
    end if;
    raise exception 'Journal entries cannot be deleted; void them instead'
      using errcode = 'check_violation';
  end if;

  if old.status = 'voided' then
    raise exception 'A voided entry is immutable' using errcode = 'check_violation';
  end if;

  if new.status <> 'voided'
     or (new.id, new.workspace_id, new.entry_type, new.entry_date, new.description, new.payee,
         new.notes, new.supersedes_id, new.fx_rate, new.client_ref, new.created_by, new.created_at)
        is distinct from
        (old.id, old.workspace_id, old.entry_type, old.entry_date, old.description, old.payee,
         old.notes, old.supersedes_id, old.fx_rate, old.client_ref, old.created_by, old.created_at)
  then
    raise exception 'Posted entries can only be voided' using errcode = 'check_violation';
  end if;

  return new;
end;
$$;

create trigger journal_entries_guard
  before update or delete on public.journal_entries
  for each row execute function private.guard_journal_entry_changes();

-- -----------------------------------------------------------------------------
-- fx_rates: workspace_id null = global rate.
-- rate = major units of to_currency per one major unit of from_currency.
-- -----------------------------------------------------------------------------
create table public.fx_rates (
  id            uuid primary key default gen_random_uuid(),
  workspace_id  uuid references public.workspaces (id) on delete cascade,
  from_currency char(3) not null references public.currencies (code),
  to_currency   char(3) not null references public.currencies (code),
  rate          numeric(28, 12) not null check (rate > 0),
  rate_date     date not null,
  source        text not null default 'manual' check (length(source) <= 60),
  created_at    timestamptz not null default now(),
  check (from_currency <> to_currency),
  unique nulls not distinct (workspace_id, from_currency, to_currency, rate_date)
);

create index fx_rates_lookup_idx
  on public.fx_rates (from_currency, to_currency, rate_date desc);

-- -----------------------------------------------------------------------------
-- Visibility helpers. Private accounts are visible only to their holder and to
-- owners/admins; an entry is visible only if every account it touches is.
-- -----------------------------------------------------------------------------
create function private.can_see_account(acct_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1
    from public.ledger_accounts a
    where a.id = acct_id
      and private.is_member(a.workspace_id, 'viewer')
      and (
        a.visibility = 'shared'
        or a.holder_user_id = (select auth.uid())
        or private.is_member(a.workspace_id, 'admin')
      )
  );
$$;

create function private.can_see_entry(target_entry uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1 from public.journal_entries e
    where e.id = target_entry
      and private.is_member(e.workspace_id, 'viewer')
  )
  and (
    private.is_member(
      (select e.workspace_id from public.journal_entries e where e.id = target_entry), 'admin')
    or not exists (
      select 1
      from public.postings p
      join public.ledger_accounts a on a.id = p.account_id
      where p.entry_id = target_entry
        and a.visibility = 'private'
        and a.holder_user_id is distinct from (select auth.uid())
    )
  );
$$;

revoke all on function private.can_see_account(uuid) from public, anon;
revoke all on function private.can_see_entry(uuid) from public, anon;
grant execute on function private.can_see_account(uuid) to authenticated;
grant execute on function private.can_see_entry(uuid) to authenticated;

revoke all on function private.validate_ledger_account() from public, anon, authenticated;
revoke all on function private.protect_system_accounts() from public, anon, authenticated;
revoke all on function private.validate_posting() from public, anon, authenticated;
revoke all on function private.check_entry_balanced() from public, anon, authenticated;
revoke all on function private.block_posting_changes() from public, anon, authenticated;
revoke all on function private.guard_journal_entry_changes() from public, anon, authenticated;

-- -----------------------------------------------------------------------------
-- RLS
-- -----------------------------------------------------------------------------
alter table public.ledger_accounts enable row level security;
alter table public.journal_entries enable row level security;
alter table public.postings        enable row level security;
alter table public.fx_rates        enable row level security;

-- ledger_accounts
create policy "members read visible accounts" on public.ledger_accounts
  for select to authenticated
  using ((select private.can_see_account(id)));

create policy "admins create accounts; members create own private accounts" on public.ledger_accounts
  for insert to authenticated
  with check (
    not is_system
    and (
      (select private.is_member(workspace_id, 'admin'))
      or (
        (select private.is_member(workspace_id, 'member'))
        and kind in ('asset', 'liability')
        and visibility = 'private'
        and holder_user_id = (select auth.uid())
      )
    )
  );

create policy "admins update accounts; holders update own private accounts" on public.ledger_accounts
  for update to authenticated
  using (
    (select private.is_member(workspace_id, 'admin'))
    or (
      (select private.is_member(workspace_id, 'member'))
      and visibility = 'private'
      and holder_user_id = (select auth.uid())
    )
  )
  with check (
    (select private.is_member(workspace_id, 'admin'))
    or (
      (select private.is_member(workspace_id, 'member'))
      and visibility = 'private'
      and holder_user_id = (select auth.uid())
    )
  );

-- Delete succeeds only for accounts with no postings (FK) and not system (trigger).
create policy "admins delete unused accounts" on public.ledger_accounts
  for delete to authenticated
  using ((select private.is_member(workspace_id, 'admin')));

-- journal_entries / postings: read-only for clients.
create policy "members read visible entries" on public.journal_entries
  for select to authenticated
  using ((select private.is_member(workspace_id, 'viewer')) and private.can_see_entry(id));

create policy "members read visible postings" on public.postings
  for select to authenticated
  using ((select private.is_member(workspace_id, 'viewer')) and private.can_see_entry(entry_id));

-- fx_rates: read global + own workspace; admins manage own workspace rates.
create policy "read global and workspace rates" on public.fx_rates
  for select to authenticated
  using (workspace_id is null or (select private.is_member(workspace_id, 'viewer')));

create policy "admins insert workspace rates" on public.fx_rates
  for insert to authenticated
  with check (workspace_id is not null and (select private.is_member(workspace_id, 'admin')));

create policy "admins update workspace rates" on public.fx_rates
  for update to authenticated
  using (workspace_id is not null and (select private.is_member(workspace_id, 'admin')))
  with check (workspace_id is not null and (select private.is_member(workspace_id, 'admin')));

create policy "admins delete workspace rates" on public.fx_rates
  for delete to authenticated
  using (workspace_id is not null and (select private.is_member(workspace_id, 'admin')));

-- Grants
revoke all on table public.ledger_accounts, public.journal_entries, public.postings, public.fx_rates
  from anon, authenticated;

grant select, insert, delete on table public.ledger_accounts to authenticated;
grant update (name, parent_id, holder_user_id, visibility, is_spendable, is_essential, provider, archived_at)
  on table public.ledger_accounts to authenticated;
grant select on table public.journal_entries to authenticated;  -- writes via RPC only (I7)
grant select on table public.postings to authenticated;         -- writes via RPC only (I7)
grant select, insert, update, delete on table public.fx_rates to authenticated;

-- Realtime: clients subscribe to entry changes (RLS applies to the stream).
do $$
begin
  if exists (select 1 from pg_publication where pubname = 'supabase_realtime') then
    alter publication supabase_realtime add table public.journal_entries;
  end if;
end;
$$;
