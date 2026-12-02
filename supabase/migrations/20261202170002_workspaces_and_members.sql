-- =============================================================================
-- Identity and workspace: profiles, workspaces, workspace_members,
-- membership helper used by every RLS policy. See docs/DATABASE.md §3.1, §8
-- and docs/SECURITY.md §4.
-- Invitations (workspace_invitations + accept_invitation) arrive in Phase 2.
-- =============================================================================

-- -----------------------------------------------------------------------------
-- profiles: one row per auth user, created automatically on sign-up.
-- -----------------------------------------------------------------------------
create table public.profiles (
  id           uuid primary key references auth.users (id) on delete cascade,
  display_name text not null check (length(trim(display_name)) between 1 and 80),
  locale       text not null default 'en' check (locale in ('en', 'sw')),
  created_at   timestamptz not null default now(),
  updated_at   timestamptz not null default now()
);

create trigger profiles_set_updated_at
  before update on public.profiles
  for each row execute function private.set_updated_at();

create function private.handle_new_user()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  insert into public.profiles (id, display_name)
  values (
    new.id,
    coalesce(
      nullif(trim(new.raw_user_meta_data ->> 'display_name'), ''),
      nullif(split_part(coalesce(new.email, ''), '@', 1), ''),
      'Member'
    )
  );
  return new;
end;
$$;

create trigger on_auth_user_created
  after insert on auth.users
  for each row execute function private.handle_new_user();

-- -----------------------------------------------------------------------------
-- workspaces
-- -----------------------------------------------------------------------------
create table public.workspaces (
  id                  uuid primary key default gen_random_uuid(),
  name                text not null check (length(trim(name)) between 1 and 80),
  base_currency       char(3) not null default 'TZS' references public.currencies (code),
  timezone            text not null default 'Africa/Dar_es_Salaam',
  safety_buffer_minor bigint not null default 0 check (safety_buffer_minor >= 0),
  created_by          uuid references auth.users (id) on delete set null,
  created_at          timestamptz not null default now(),
  updated_at          timestamptz not null default now()
);

create trigger workspaces_set_updated_at
  before update on public.workspaces
  for each row execute function private.set_updated_at();

-- -----------------------------------------------------------------------------
-- workspace_members
-- -----------------------------------------------------------------------------
create table public.workspace_members (
  workspace_id uuid not null references public.workspaces (id) on delete cascade,
  user_id      uuid not null references auth.users (id) on delete cascade,
  role         public.member_role not null default 'member',
  joined_at    timestamptz not null default now(),
  primary key (workspace_id, user_id)
);

create index workspace_members_user_id_idx on public.workspace_members (user_id);

-- -----------------------------------------------------------------------------
-- Membership helpers (security definer: they read workspace_members without
-- RLS to avoid policy recursion). Fixed search_path, private schema.
-- -----------------------------------------------------------------------------

-- True when the current user is a member of ws with min_role or higher.
create function private.is_member(ws uuid, min_role public.member_role default 'viewer')
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1
    from public.workspace_members m
    where m.workspace_id = ws
      and m.user_id = (select auth.uid())
      and m.role <= min_role
  );
$$;

-- The current user's role in ws, or null when not a member.
create function private.member_role(ws uuid)
returns public.member_role
language sql
stable
security definer
set search_path = ''
as $$
  select m.role
  from public.workspace_members m
  where m.workspace_id = ws
    and m.user_id = (select auth.uid());
$$;

-- True when the current user shares at least one workspace with other_user.
create function private.shares_workspace(other_user uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1
    from public.workspace_members a
    join public.workspace_members b on b.workspace_id = a.workspace_id
    where a.user_id = (select auth.uid())
      and b.user_id = other_user
  );
$$;

revoke all on function private.is_member(uuid, public.member_role) from public, anon;
revoke all on function private.member_role(uuid) from public, anon;
revoke all on function private.shares_workspace(uuid) from public, anon;
revoke all on function private.handle_new_user() from public, anon, authenticated;
grant execute on function private.is_member(uuid, public.member_role) to authenticated;
grant execute on function private.member_role(uuid) to authenticated;
grant execute on function private.shares_workspace(uuid) to authenticated;

-- -----------------------------------------------------------------------------
-- Invariant I9: every workspace keeps at least one owner.
-- Deferred so a role swap inside one transaction is allowed.
-- Skipped when the workspace itself is gone (cascade delete).
-- -----------------------------------------------------------------------------
create function private.ensure_workspace_has_owner()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if exists (select 1 from public.workspaces w where w.id = old.workspace_id)
     and not exists (
       select 1 from public.workspace_members m
       where m.workspace_id = old.workspace_id and m.role = 'owner'
     )
  then
    raise exception 'A workspace must keep at least one owner'
      using errcode = 'check_violation';
  end if;
  return null;
end;
$$;

create constraint trigger workspace_members_keep_owner
  after update or delete on public.workspace_members
  deferrable initially deferred
  for each row execute function private.ensure_workspace_has_owner();

-- Admins may not create, change or remove owners, and only owners grant 'owner'.
create function private.guard_member_changes()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  actor_role public.member_role;
begin
  -- Service role / migrations (no auth.uid()) are not restricted here.
  if (select auth.uid()) is null then
    return coalesce(new, old);
  end if;

  -- Bootstrap: the first member of a brand-new workspace (inserted by the
  -- create_workspace RPC; RLS prevents clients from doing this directly).
  if tg_op = 'INSERT' and not exists (
    select 1 from public.workspace_members m where m.workspace_id = new.workspace_id
  ) then
    return new;
  end if;

  actor_role := private.member_role(coalesce(new.workspace_id, old.workspace_id));

  -- Leaving: any member may delete their own membership.
  if tg_op = 'DELETE' and old.user_id = (select auth.uid()) then
    return old;
  end if;

  if actor_role is distinct from 'owner' then
    if (tg_op in ('UPDATE', 'DELETE') and old.role = 'owner')
       or (tg_op in ('INSERT', 'UPDATE') and new.role = 'owner') then
      raise exception 'Only an owner can add, change or remove an owner'
        using errcode = 'insufficient_privilege';
    end if;
  end if;

  if tg_op = 'UPDATE' and (new.workspace_id <> old.workspace_id or new.user_id <> old.user_id) then
    raise exception 'Membership keys cannot be changed' using errcode = 'check_violation';
  end if;

  return coalesce(new, old);
end;
$$;

create trigger workspace_members_guard
  before insert or update or delete on public.workspace_members
  for each row execute function private.guard_member_changes();

revoke all on function private.ensure_workspace_has_owner() from public, anon, authenticated;
revoke all on function private.guard_member_changes() from public, anon, authenticated;

-- -----------------------------------------------------------------------------
-- RLS
-- -----------------------------------------------------------------------------
alter table public.profiles          enable row level security;
alter table public.workspaces        enable row level security;
alter table public.workspace_members enable row level security;

-- profiles: see yourself and people you share a workspace with; edit yourself.
create policy "read own or co-member profiles" on public.profiles
  for select to authenticated
  using (id = (select auth.uid()) or (select private.shares_workspace(id)));

create policy "update own profile" on public.profiles
  for update to authenticated
  using (id = (select auth.uid()))
  with check (id = (select auth.uid()));

-- workspaces: members read; owner/admin update. Creation via create_workspace()
-- RPC only (no insert policy). Deletion via a Phase 2 RPC (no delete policy).
create policy "members read workspace" on public.workspaces
  for select to authenticated
  using ((select private.is_member(id, 'viewer')));

create policy "admins update workspace" on public.workspaces
  for update to authenticated
  using ((select private.is_member(id, 'admin')))
  with check ((select private.is_member(id, 'admin')));

-- workspace_members: members read the roster; owner/admin manage it
-- (owner-specific limits enforced by the guard trigger); anyone may leave.
create policy "members read roster" on public.workspace_members
  for select to authenticated
  using ((select private.is_member(workspace_id, 'viewer')));

create policy "admins add members" on public.workspace_members
  for insert to authenticated
  with check ((select private.is_member(workspace_id, 'admin')));

create policy "admins change roles" on public.workspace_members
  for update to authenticated
  using ((select private.is_member(workspace_id, 'admin')))
  with check ((select private.is_member(workspace_id, 'admin')));

create policy "admins remove members or self leaves" on public.workspace_members
  for delete to authenticated
  using (
    user_id = (select auth.uid())
    or (select private.is_member(workspace_id, 'admin'))
  );

-- Grants: nothing for anon; only what the policies above allow for authenticated.
revoke all on table public.profiles, public.workspaces, public.workspace_members from anon, authenticated;
grant select on table public.profiles to authenticated;
grant update (display_name, locale) on table public.profiles to authenticated;
grant select on table public.workspaces to authenticated;
grant update (name, timezone, safety_buffer_minor) on table public.workspaces to authenticated;
grant select, insert, delete on table public.workspace_members to authenticated;
grant update (role) on table public.workspace_members to authenticated;
