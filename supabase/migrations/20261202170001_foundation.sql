-- =============================================================================
-- Foundation: private schema, enums, shared helpers, currencies, FX rates.
-- See docs/DATABASE.md §1–§3.2.
-- =============================================================================

-- Private schema: helper functions that must NOT be exposed through the API.
-- (Only `public` and `graphql_public` are exposed; see supabase/config.toml.)
create schema if not exists private;
revoke all on schema private from public, anon;
grant usage on schema private to authenticated;

-- -----------------------------------------------------------------------------
-- Enums. member_role order matters: owner < admin < member < viewer,
-- so "role <= 'member'" means "member or higher".
-- -----------------------------------------------------------------------------
create type public.member_role     as enum ('owner', 'admin', 'member', 'viewer');
create type public.ledger_kind     as enum ('asset', 'liability', 'income', 'expense', 'equity');
create type public.account_subtype as enum (
  'cash', 'mobile_money', 'bank', 'savings', 'chama', 'receivable',
  'loan', 'credit', 'payable', 'property', 'vehicle', 'livestock', 'equipment', 'other'
);
create type public.visibility      as enum ('shared', 'private');
create type public.entry_type      as enum (
  'income', 'expense', 'transfer', 'exchange', 'opening_balance',
  'adjustment', 'debt_payment', 'valuation', 'write_off'
);
create type public.entry_status    as enum ('posted', 'voided');

-- -----------------------------------------------------------------------------
-- Generic helpers
-- -----------------------------------------------------------------------------

-- Keeps updated_at current on any table that has it.
create function private.set_updated_at()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  new.updated_at := now();
  return new;
end;
$$;

-- Banker's rounding (round half to even) to an integer.
-- Postgres round(numeric) rounds half away from zero; money conversion must not
-- be biased, so all FX conversion goes through this function.
create function private.round_half_even(x numeric)
returns bigint
language plpgsql
immutable
strict
set search_path = ''
as $$
declare
  f numeric := floor(x);
  d numeric := x - f;
begin
  if d > 0.5 then
    return (f + 1)::bigint;
  elsif d < 0.5 then
    return f::bigint;
  elsif mod(f, 2) = 0 then
    return f::bigint;
  else
    return (f + 1)::bigint;
  end if;
end;
$$;

-- Converts an amount in minor units of one currency to minor units of another.
-- rate = how many MAJOR units of the target currency one MAJOR unit of the
-- source currency is worth (e.g. 1 USD = 2650 TZS → rate 2650).
create function private.convert_minor(
  amount_minor bigint,
  rate numeric,
  from_exponent smallint,
  to_exponent smallint
)
returns bigint
language sql
immutable
strict
set search_path = ''
as $$
  select private.round_half_even(
    amount_minor::numeric * rate * power(10::numeric, (to_exponent - from_exponent)::numeric)
  );
$$;

revoke all on function private.round_half_even(numeric) from public, anon;
revoke all on function private.convert_minor(bigint, numeric, smallint, smallint) from public, anon;
grant execute on function private.round_half_even(numeric) to authenticated;
grant execute on function private.convert_minor(bigint, numeric, smallint, smallint) to authenticated;

-- -----------------------------------------------------------------------------
-- Currencies (ISO 4217). Reference data: read-only to clients.
-- -----------------------------------------------------------------------------
create table public.currencies (
  code       char(3)  primary key check (code ~ '^[A-Z]{3}$'),
  name       text     not null,
  minor_unit smallint not null check (minor_unit between 0 and 4),
  symbol     text     not null
);

alter table public.currencies enable row level security;

create policy "authenticated read currencies" on public.currencies
  for select to authenticated
  using (true);

revoke all on table public.currencies from anon, authenticated;
grant select on table public.currencies to authenticated;

insert into public.currencies (code, name, minor_unit, symbol) values
  ('TZS', 'Tanzanian Shilling',   2, 'TSh'),
  ('USD', 'US Dollar',            2, '$'),
  ('KES', 'Kenyan Shilling',      2, 'KSh'),
  ('UGX', 'Ugandan Shilling',     0, 'USh'),
  ('RWF', 'Rwandan Franc',        0, 'FRw'),
  ('BIF', 'Burundian Franc',      0, 'FBu'),
  ('EUR', 'Euro',                 2, '€'),
  ('GBP', 'Pound Sterling',       2, '£'),
  ('ZAR', 'South African Rand',   2, 'R'),
  ('AED', 'UAE Dirham',           2, 'AED'),
  ('CNY', 'Chinese Yuan',         2, '¥'),
  ('INR', 'Indian Rupee',         2, '₹');
