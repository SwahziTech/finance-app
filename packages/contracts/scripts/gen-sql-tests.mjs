#!/usr/bin/env node
// Generates supabase/tests/90_contract_vectors.test.sql from the golden vectors
// in packages/contracts/vectors/. The vectors are the single source of truth;
// the SQL file is derived and must never be edited by hand.
//
// Usage:
//   node packages/contracts/scripts/gen-sql-tests.mjs          # write the file
//   node packages/contracts/scripts/gen-sql-tests.mjs --check  # fail if out of date (CI)
//
// No dependencies: Node built-ins only.

import { createHash } from 'node:crypto';
import { readFileSync, writeFileSync, existsSync } from 'node:fs';
import { dirname, join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';

const here = dirname(fileURLToPath(import.meta.url));
const root = resolve(here, '..', '..', '..');
const vectorsDir = join(here, '..', 'vectors');
const outFile = join(root, 'supabase', 'tests', '90_contract_vectors.test.sql');

const fx = JSON.parse(readFileSync(join(vectorsDir, 'fx_conversion.json'), 'utf8'));
const ledger = JSON.parse(readFileSync(join(vectorsDir, 'ledger_scenarios.json'), 'utf8'));

const TEST_USER = '7e57a000-0000-4000-8000-000000000001';
const MISSING_ACCOUNT = '00000000-0000-0000-0000-000000000001';

// --- helpers -----------------------------------------------------------------

/** SQL string literal with quotes escaped. */
const lit = (s) => `'${String(s).replace(/'/g, "''")}'`;

/** Deterministic UUID (v4-shaped) for a scenario step, so retries reuse it. */
function refUuid(scenarioId, ref) {
  const h = createHash('md5').update(`${scenarioId}:${ref}`).digest('hex');
  return `${h.slice(0, 8)}-${h.slice(8, 12)}-4${h.slice(13, 16)}-8${h.slice(17, 20)}-${h.slice(20, 32)}`;
}

const wsName = (id) => `vector:${id}`;
const wsExpr = (id) => `pg_temp.ws(${lit(wsName(id))})`;

function accountExpr(scenarioId, name) {
  if (name === '__missing__') return `${lit(MISSING_ACCOUNT)}::uuid`;
  return `pg_temp.acct(${lit(wsName(scenarioId))}, ${lit(name)})`;
}

function payloadExpr(scenarioId, step) {
  const lines = step.lines.map((l) => {
    const parts = [
      `'account_id', ${accountExpr(scenarioId, l.account)}`,
      `'amount_minor', ${lit(l.amount_minor)}`,
    ];
    if (l.currency) parts.push(`'currency', ${lit(l.currency)}`);
    if (l.memo) parts.push(`'memo', ${lit(l.memo)}`);
    return `jsonb_build_object(${parts.join(', ')})`;
  });
  const fields = [
    `'workspace_id', ${wsExpr(scenarioId)}`,
    `'client_ref', ${lit(refUuid(scenarioId, step.ref))}`,
    `'entry_type', ${lit(step.entry_type)}`,
    `'entry_date', ${lit(step.entry_date)}`,
  ];
  if (step.fx_rates) fields.push(`'fx_rates', ${lit(JSON.stringify(step.fx_rates))}::jsonb`);
  fields.push(`'lines', jsonb_build_array(\n      ${lines.join(',\n      ')})`);
  return `jsonb_build_object(\n    ${fields.join(',\n    ')})`;
}

// --- generation --------------------------------------------------------------

const out = [];
let tests = 0;
const t = (sql) => { tests += 1; out.push(sql); };

const { from, to } = ledger.period;

for (const c of fx.cases) {
  t(`select is(private.convert_minor(${c.amount_minor}::bigint, ${lit(c.rate)}::numeric, ${c.from_exponent}::smallint, ${c.to_exponent}::smallint), ${c.expected_minor}::bigint, ${lit(`fx: ${c.id}`)});`);
}

out.push('');
out.push('-- Act as the test user from here on (RLS applies).');
out.push(`select set_config('request.jwt.claims', ${lit(JSON.stringify({ sub: TEST_USER, role: 'authenticated' }))}, true);`);
out.push('set local role authenticated;');

const postedRefs = new Map(); // scenario -> Map(ref -> step)

for (const s of ledger.scenarios) {
  const label = (msg) => lit(`${s.id}: ${msg}`);
  const refs = new Map();
  postedRefs.set(s.id, refs);

  out.push('');
  out.push(`-- ===== ${s.id}: ${s.description}`);
  t(`select ok(public.create_workspace(${lit(wsName(s.id))}) is not null, ${label('workspace created')});`);

  for (const a of s.accounts) {
    out.push(
      `insert into public.ledger_accounts (workspace_id, kind, subtype, name, currency, is_spendable) values (${wsExpr(s.id)}, ${lit(a.kind)}, ${lit(a.subtype)}, ${lit(a.name)}, ${lit(a.currency)}, ${a.spendable ? 'true' : 'false'});`,
    );
  }

  for (const step of s.steps) {
    switch (step.op) {
      case 'post':
        refs.set(step.ref, step);
        t(`select ok(public.post_entry(${payloadExpr(s.id, step)}) is not null, ${label(`posts ${step.ref}`)});`);
        break;
      case 'retry': {
        const orig = refs.get(step.ref);
        if (!orig) throw new Error(`${s.id}: retry of unknown ref ${step.ref}`);
        t(`select is(public.post_entry(${payloadExpr(s.id, orig)}), (select id from public.journal_entries where client_ref = ${lit(refUuid(s.id, step.ref))}), ${label(`retry of ${step.ref} returns the same entry`)});`);
        break;
      }
      case 'void':
        t(`select lives_ok($sql$ select public.void_entry((select id from public.journal_entries where client_ref = ${lit(refUuid(s.id, step.ref))}), ${lit(step.reason)}) $sql$, ${label(`voids ${step.ref}`)});`);
        break;
      case 'reject':
        t(`select throws_ok($sql$ select public.post_entry(${payloadExpr(s.id, step)}) $sql$, ${lit(step.errcode)}, null, ${label(`rejects ${step.ref}`)});`);
        break;
      default:
        throw new Error(`${s.id}: unknown op ${step.op}`);
    }
  }

  const e = s.expect;
  const report = `public.report_income_expense(${wsExpr(s.id)}, ${lit(from)}, ${lit(to)})`;
  const balances = `public.account_balances(${wsExpr(s.id)})`;

  t(`select is((select coalesce(sum(amount_base_minor::bigint), 0)::text from ${report} where kind = 'income'), ${lit(e.income_total_base_minor)}, ${label('income total')});`);
  t(`select is((select coalesce(sum(amount_base_minor::bigint), 0)::text from ${report} where kind = 'expense'), ${lit(e.expense_total_base_minor)}, ${label('expense total')});`);

  const cats = Object.entries(e.category_totals_base_minor);
  t(`select is((select count(*)::int from ${report} where amount_base_minor <> '0'), ${cats.length}, ${label('number of categories with activity')});`);
  for (const [name, amount] of cats) {
    t(`select is((select amount_base_minor from ${report} where account_name = ${lit(name)}), ${lit(amount)}, ${label(`category ${name}`)});`);
  }

  for (const [name, amount] of Object.entries(e.balances_minor)) {
    t(`select is((select balance_minor from ${balances} where name = ${lit(name)}), ${lit(amount)}, ${label(`balance ${name}`)});`);
  }
  for (const [name, amount] of Object.entries(e.base_balances_minor ?? {})) {
    t(`select is((select base_balance_minor from ${balances} where name = ${lit(name)}), ${lit(amount)}, ${label(`base balance ${name}`)});`);
  }
  for (const [ref, rate] of Object.entries(e.entry_fx_rates ?? {})) {
    t(`select is((select fx_rate from public.journal_entries where client_ref = ${lit(refUuid(s.id, ref))}), ${lit(rate)}::numeric, ${label(`stored rate for ${ref}`)});`);
  }
  t(`select is((select count(*)::int from public.journal_entries where workspace_id = ${wsExpr(s.id)}), ${e.entry_count}, ${label('entry count')});`);

  // Every scenario must leave the ledger balanced in base currency overall.
  t(`select is((select coalesce(sum(base_balance_minor::bigint), 0)::text from ${balances}), '0', ${label('trial balance is zero')});`);
}

const header = `-- =============================================================================
-- GENERATED FILE — do not edit.
-- Source: packages/contracts/vectors/*.json
-- Regenerate: node packages/contracts/scripts/gen-sql-tests.mjs
-- =============================================================================
begin;
create extension if not exists pgtap with schema extensions;
set local search_path = public, extensions;

select plan(${tests});

-- Test user (synthetic).
insert into auth.users (id, instance_id, aud, role, email, raw_app_meta_data, raw_user_meta_data, created_at, updated_at)
values (${lit(TEST_USER)}, '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated',
        'vectors@example.test', '{}', '{}', now(), now());

-- Lookup helpers (run as the caller, so RLS applies).
create function pg_temp.ws(p_name text) returns uuid language sql stable as
  $fn$ select id from public.workspaces where name = p_name $fn$;
create function pg_temp.acct(p_ws text, p_name text) returns uuid language sql stable as
  $fn$ select a.id from public.ledger_accounts a join public.workspaces w on w.id = a.workspace_id
       where w.name = p_ws and a.name = p_name and a.archived_at is null $fn$;
`;

const footer = `
select * from finish();
rollback;
`;

const content = `${header}\n${out.join('\n')}\n${footer}`;

if (process.argv.includes('--check')) {
  const current = existsSync(outFile) ? readFileSync(outFile, 'utf8') : '';
  if (current !== content) {
    console.error('supabase/tests/90_contract_vectors.test.sql is out of date. Run: node packages/contracts/scripts/gen-sql-tests.mjs');
    process.exit(1);
  }
  console.log(`Contract vector tests are up to date (${tests} assertions).`);
} else {
  writeFileSync(outFile, content);
  console.log(`Wrote ${outFile} (${tests} assertions).`);
}
