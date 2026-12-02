#!/usr/bin/env node
// Runs the pgTAP files in supabase/tests against the LINKED project through
// `supabase db query` (Management API) — no Docker needed.
//
// `supabase db query` only returns the last result set, so each file is copied
// to a temp file where:
//   * every top-level assertion (`select ok(` / `is(` / `isnt(` / `throws_ok(` /
//     `lives_ok(` at the start of a line) is rewritten to insert its TAP text
//     into a temp log table, and
//   * `select * from finish();` is replaced by one query that returns the plan
//     line plus every failing assertion with its diagnostics.
// Each test file still runs inside its own BEGIN ... ROLLBACK.
//
// Usage: node supabase/scripts/run-tests.mjs [file-filter]
// Exit code 1 when any test fails. No dependencies.

import { execFileSync } from 'node:child_process';
import { mkdtempSync, readdirSync, readFileSync, writeFileSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';

const here = dirname(fileURLToPath(import.meta.url));
const root = resolve(here, '..', '..');
const testsDir = join(root, 'supabase', 'tests');
const filter = process.argv[2] ?? '';

const LOG_TABLE = `create temp table __tap_log (id bigint generated always as identity, line text) on commit drop;
grant insert, select on pg_temp.__tap_log to public;`;

const REPORT = `select json_build_object(
  'plan',   (select string_agg(f, E'\\n') from finish() f),
  'total',  (select count(*) from pg_temp.__tap_log),
  'failed', (select coalesce(json_agg(line order by id), '[]'::json)
               from pg_temp.__tap_log where line like 'not ok%')
)::text as report;`;

const ASSERTION = /^select (ok|is|isnt|throws_ok|lives_ok)\(/gm;

function instrument(file, sql) {
  if (!sql.includes('select * from finish();')) throw new Error(`${file}: missing "select * from finish();"`);
  const planLine = /^select (no_plan\(\)|plan\(\d+\));$/m;
  if (!planLine.test(sql)) throw new Error(`${file}: missing a plan line`);
  return sql
    .replace(planLine, (m) => `${m}\n${LOG_TABLE}`)
    .replace(ASSERTION, 'insert into pg_temp.__tap_log (line) select $1(')
    .replace('select * from finish();', REPORT);
}

const files = readdirSync(testsDir).filter((f) => f.endsWith('.sql') && f.includes(filter)).sort();
const work = mkdtempSync(join(tmpdir(), 'ff-db-tests-'));
let failures = 0;

try {
  for (const file of files) {
    const tmp = join(work, file);
    writeFileSync(tmp, instrument(file, readFileSync(join(testsDir, file), 'utf8')));

    let out;
    try {
      out = execFileSync('supabase', ['db', 'query', '--linked', '-f', tmp], {
        cwd: root, encoding: 'utf8', stdio: ['ignore', 'pipe', 'pipe'], shell: process.platform === 'win32',
      });
    } catch (err) {
      failures += 1;
      console.log(`✗ ${file}: query failed`);
      console.log(String(err.stdout || '') + String(err.stderr || ''));
      continue;
    }

    const json = JSON.parse(out.slice(out.indexOf('{')));
    const report = JSON.parse(json.rows[0].report);
    const failed = report.failed;
    const planOk = !/Looks like/.test(report.plan ?? '');
    if (failed.length === 0 && planOk) {
      console.log(`✓ ${file}: ${report.total} passed`);
    } else {
      failures += failed.length || 1;
      console.log(`✗ ${file}: ${failed.length} of ${report.total} failed`);
      for (const f of failed) console.log(`    ${f.replace(/\n/g, '\n    ')}`);
      if (!planOk) console.log(`    ${report.plan}`);
    }
  }
} finally {
  rmSync(work, { recursive: true, force: true });
}

console.log(failures === 0 ? '\nAll database tests passed.' : `\n${failures} failure(s).`);
process.exit(failures === 0 ? 0 : 1);
