-- =============================================================================
-- audit_log: append-only record of every write to workspace data.
-- Written only by triggers; owners/admins can read it. See docs/SECURITY.md §8.
-- =============================================================================

create table public.audit_log (
  id           bigint generated always as identity primary key,
  workspace_id uuid not null references public.workspaces (id) on delete cascade,
  actor_id     uuid,
  action       text not null check (action in ('INSERT', 'UPDATE', 'DELETE')),
  table_name   text not null,
  record_id    text not null,
  before       jsonb,
  after        jsonb,
  at           timestamptz not null default now()
);

create index audit_log_workspace_at_idx on public.audit_log (workspace_id, at desc);

create function private.write_audit_log()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  row_data jsonb := to_jsonb(coalesce(new, old));
  ws uuid;
  rec text;
begin
  -- Whole-workspace deletion: the audit rows are removed with the workspace.
  if tg_op = 'DELETE' and current_setting('app.allow_ledger_delete', true) = 'on' then
    return old;
  end if;

  if tg_table_name = 'workspaces' then
    ws := (row_data ->> 'id')::uuid;
  else
    ws := (row_data ->> 'workspace_id')::uuid;
  end if;

  -- Global rows (e.g. fx_rates without a workspace) and rows whose workspace is
  -- already gone (cascade from a deleted workspace): nothing to log.
  if ws is null or not exists (select 1 from public.workspaces w where w.id = ws) then
    return coalesce(new, old);
  end if;

  rec := coalesce(row_data ->> 'id', concat_ws(':', row_data ->> 'workspace_id', row_data ->> 'user_id'));

  insert into public.audit_log (workspace_id, actor_id, action, table_name, record_id, before, after)
  values (
    ws,
    (select auth.uid()),
    tg_op,
    tg_table_name,
    rec,
    case when tg_op in ('UPDATE', 'DELETE') then to_jsonb(old) end,
    case when tg_op in ('INSERT', 'UPDATE') then to_jsonb(new) end
  );

  return coalesce(new, old);
end;
$$;

revoke all on function private.write_audit_log() from public, anon, authenticated;

create trigger audit_workspaces
  after insert or update or delete on public.workspaces
  for each row execute function private.write_audit_log();

create trigger audit_workspace_members
  after insert or update or delete on public.workspace_members
  for each row execute function private.write_audit_log();

create trigger audit_ledger_accounts
  after insert or update or delete on public.ledger_accounts
  for each row execute function private.write_audit_log();

create trigger audit_journal_entries
  after insert or update or delete on public.journal_entries
  for each row execute function private.write_audit_log();

create trigger audit_postings
  after insert or update or delete on public.postings
  for each row execute function private.write_audit_log();

create trigger audit_fx_rates
  after insert or update or delete on public.fx_rates
  for each row execute function private.write_audit_log();

alter table public.audit_log enable row level security;

create policy "admins read audit log" on public.audit_log
  for select to authenticated
  using ((select private.is_member(workspace_id, 'admin')));

revoke all on table public.audit_log from anon, authenticated;
grant select on table public.audit_log to authenticated;
