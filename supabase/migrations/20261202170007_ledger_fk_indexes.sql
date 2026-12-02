-- =============================================================================
-- Cover the ledger foreign keys flagged by the Supabase performance advisor.
-- Left unindexed on purpose (INFO only): FKs to the tiny `currencies` table and
-- to auth.users (created_by / voided_by), which are only used on user deletion.
-- =============================================================================

create index postings_workspace_entry_idx
  on public.postings (workspace_id, entry_id);

create index journal_entries_supersedes_idx
  on public.journal_entries (workspace_id, supersedes_id)
  where supersedes_id is not null;

create index ledger_accounts_parent_idx
  on public.ledger_accounts (workspace_id, parent_id)
  where parent_id is not null;

create index ledger_accounts_holder_idx
  on public.ledger_accounts (holder_user_id)
  where holder_user_id is not null;
