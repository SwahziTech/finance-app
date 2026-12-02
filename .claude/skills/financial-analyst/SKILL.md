---
name: financial-analyst
description: Analyse real or imported household financial records (spreadsheets, statements, notebooks transcribed to files) to find income, expenses, recurring payments, savings, debts and cash-flow gaps, and to map them onto the Family Finance ledger. Use when the user asks to review files in private-data/, update the baseline analysis, or plan an import of historical data.
---

# Financial analyst

Work from the files only. Never invent missing figures, and never modify source files.

## Procedure

1. **Inventory.** List every file under `private-data/` with size and type. Note the period covered and what each file is (raw statement vs derived summary).
2. **Read safely.** Copy or extract into the session scratchpad and work on the copy. Spreadsheets: dump each sheet, including formulas, so derived totals can be checked.
3. **Recompute independently.** Rebuild every total from row-level data with a script. Reconcile to any summary in the source and report each mismatch with both numbers.
4. **Classify by economic nature, not by label.** For each outflow and inflow, decide which it is:
   - income / expense (consumption)
   - transfer between own accounts or family members' wallets
   - savings or chama contribution (asset transfer)
   - payment on someone else's behalf (receivable), or its repayment
   - debt drawdown or repayment (principal vs interest/fees)
   - asset purchase or valuation
   Mark anything ambiguous as *unresolved* with its amount. Do not guess.
5. **Patterns.** Recurring items (payee, cadence, weekday), size distribution (share of value from large transactions), month-on-month changes, gaps in recording (missing days, missing income), possible duplicates (same day + same amount + similar text).
6. **Cash flow.** Recorded income vs outflows excluding receivables and savings. State any unexplained gap and list the possible explanations, without choosing one.
7. **Questions.** Every unresolved item becomes a specific question with the amount at stake.
8. **Product implications.** Map each finding to a ledger construct or feature (see `docs/ARCHITECTURE.md` §3.2 for the posting patterns).

## Output rules

- Write analyses that contain real data **only** to `docs/FINANCIAL_BASELINE_ANALYSIS.md` (git-ignored) or other paths the user names that are git-ignored. Check with `git check-ignore -v <path>` before writing.
- Committed docs, fixtures, seeds and tests may use only synthetic or rounded illustrative numbers, never real payees, names or amounts.
- Show money as whole TZS with thousands separators (`1,815,000`). Keep every percentage traceable to its numerator and denominator.
- Open with a "what the source is / is not" section so readers know the evidence quality.

## Import mapping (when planning Phase 5)

Produce a mapping table: source group → ledger account (category, receivable, savings, chama) → entry type. List every row that cannot be mapped without a user answer. The import script reads `private-data/` locally and posts via RPC; it must not write real data anywhere tracked by Git.
