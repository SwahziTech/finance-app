# Product Requirements — Family Finance MVP

| | |
|---|---|
| Status | Draft for approval |
| Updated | 2026-12-02 |
| Related | [ARCHITECTURE](ARCHITECTURE.md) · [DATABASE](DATABASE.md) · [SECURITY](SECURITY.md) · [ROADMAP](ROADMAP.md) |

## 1. Problem

Tanzanian families manage money across cash, several mobile-money wallets and bank accounts. Income often mixes a fixed salary with unpredictable side income. Money also moves between family members, into chamas (rotating savings groups), and out on behalf of employers or relatives who are expected to repay. Notebooks and spreadsheets cannot tell these apart, so families cannot answer three basic questions:

1. **How much can we safely spend until the next payday?**
2. **Where did the money actually go, and where did it come from?**
3. **What do we own, what do we owe, and what is owed to us?**

A three-month baseline review of one household (kept private and out of Git) showed exactly these failures. Transfers, savings and reimbursable work costs were all counted as spending. About a third of transactions could not be classified. Recorded income could not explain recorded outflows.

## 2. Goals and non-goals

**Goals (MVP)**

- G1. One shared **family workspace** where members record and see money in real time, with role-based permissions.
- G2. A **ledger-based** record where every transaction balances, so totals can always be reconciled with real account balances.
- G3. **Transfers, savings contributions and reimbursable payments never count as income or expense.**
- G4. A trustworthy **Money Between Paydays** figure, for fixed and irregular income alike.
- G5. Entry fast enough for daily use on Android: **10 seconds or less for a repeat transaction.**
- G6. TZS by default. The family uses only TZS today; the design handles other currencies correctly when they are added.

**Non-goals (MVP)**

- Automatic bank or mobile-money synchronisation, and SMS parsing
- Investment or trading features, and financial advice
- Business accounting: invoices, VAT, payroll
- iOS app (Flutter keeps this possible later)
- Full offline-first sync (MVP is online-first with safe retries; see ROADMAP)

## 3. Users and roles

| Persona | Needs |
|---|---|
| **Primary earner / family finance lead** | Sees everything, sets budgets, tracks receivables and debts, plans to payday |
| **Spouse / co-manager** | Records household spending, manages their own wallet, sees the household budget |
| **Contributing member** (e.g. an adult child) | Records their own transactions in shared accounts |
| **Viewer** (e.g. a trusted relative or advisor) | Read-only access to reports |

| Role | Read shared data | Record transactions | Manage accounts, categories, budgets | Manage members | Delete workspace |
|---|:-:|:-:|:-:|:-:|:-:|
| Owner | ✓ | ✓ | ✓ | ✓ | ✓ |
| Admin | ✓ | ✓ | ✓ | ✓ (not owners) | — |
| Member | ✓ | ✓ | Own private accounts only | — | — |
| Viewer | ✓ | — | — | — | — |

Accounts are either **shared** (visible to all members) or **private** (visible only to the account holder and owners/admins). Workspace totals shown to a user include only accounts they can see.

## 4. MVP features

Each feature lists its acceptance criteria (**AC**).

### 4.1 Family workspace and permissions

- Create a workspace, with TZS as base currency and Africa/Dar_es_Salaam as time zone. Invite members by email with a role. Change roles, remove members, leave.
- A user may belong to several workspaces and switch between them.
- **First workspace (decided):** the primary earner as owner and the spouse as member. The spouse holds her own wallet account, which is shared, so allowances are visible as transfers and her spending as expenses.
- **AC:** A viewer cannot create or edit anything, and this is enforced by the database, not just hidden in the UI. Removing a member revokes access immediately. Every membership change is audit-logged.

### 4.2 Dashboard

- Money Between Paydays card: safe-to-spend, per-day allowance, days to payday
- Balances by account group (cash, mobile money, bank, savings, chama), net worth, receivables and debts
- This period: income vs expense, top categories, budget progress
- Upcoming items: bills, chama contributions, debt installments, expected income
- "Needs review": unclassified transactions, unreconciled accounts
- **AC:** The dashboard updates within about 2 seconds when another member posts a transaction (Realtime). All figures match the Reports screen for the same period.

### 4.3 Accounts and mobile money

- Account types: **cash, mobile money, bank, savings, chama, receivable (owed to us), loan/credit (we owe), asset** (see 4.10)
- Mobile-money accounts record the provider (free text with presets such as M-Pesa, Mixx by Yas, Airtel Money, HaloPesa, AzamPesa), plus an optional phone label (masked)
- Each account has a currency, an owner (family member, optional), visibility, a "counts as spendable cash" flag, and an opening balance with a date
- **Reconcile:** enter the real balance from the wallet or bank, and the app posts a visible adjustment for any difference
- **AC:** An account balance always equals the sum of its ledger postings. An account with any transaction history cannot be deleted, only archived.

### 4.4 Income and expenses

- Record income or expense: amount, account, category, date, payee, note
- **Split** one payment across several categories
- **Fees:** add a mobile-money or bank fee in the same transaction, posted as a "Fees & charges" expense
- **Needs review:** save with the "Uncategorised" category and fix later
- Payee memory suggests the category last used for that payee
- Income records whether it is **fixed** (from a pay schedule) or **irregular**
- **AC:** A repeat transaction (same payee) takes 4 taps or fewer. Splits must sum exactly to the total, with no rounding drift.

### 4.5 Transfers

- Move money between any two accounts the user can access: wallet → wallet, cash → bank, to a family member's wallet, into a chama or savings account, to a receivable (paid on someone's behalf), from a receivable (repayment)
- Cross-currency transfer with an entered rate or received amount; the implied rate is shown
- Optional fee, recorded as an expense
- **AC:** Transfers (excluding fees) **never** appear in income, expense, budget or category reports. This is guaranteed structurally by the ledger, and tested.

### 4.6 Categories

- A two-level hierarchy (group → category) for income and for expense, seeded with Tanzania-relevant defaults: Food & groceries, Transport (boda, bajaji, ride-hailing, fuel), Utilities (LUKU, water, gas), School fees, Health, Family support, Social & contributions, Phone & data (bando), Fees & charges, Other (side activities such as farming are recorded here; no separate farm tracking)
- Rename, merge, archive. Category labels can be translated (English and Swahili).
- **AC:** Merging categories moves all history. Archived categories stay in old reports.

### 4.7 Budgets

- A budget amount per expense category, per **calendar month** or per **pay cycle** (payday to payday)
- Progress, remaining amount and projected overspend; optional rollover of unspent amounts
- **AC:** Budget "spent" equals the category expense in the reports for the same period, including split portions.

### 4.8 Savings

- Savings goals (target, date, linked savings or chama account); progress is the linked account balance
- **Chama:** contribution schedule (amount, frequency, day), payout date, contributions posted as transfers, payout as a transfer back
- **AC:** Contributions reduce spendable cash and increase savings. They do not increase expenses.

### 4.9 Debts and receivables

- **We owe:** loans and credit, with lender, principal, interest rate or fee, due date and installments. A repayment splits into principal (transfer) and interest/fees (expense).
- **Owed to us:** receivables (employer advances, loans to relatives), with expected repayment date. Unrecoverable amounts can be written off to an expense category.
- **AC:** A debt's outstanding balance equals its ledger balance. Overdue items appear on the dashboard.

### 4.10 Assets

- Non-cash assets (vehicle, land, house, livestock, equipment) with purchase cost and dated valuations
- Valuation changes are recorded against equity and **excluded** from income and expense
- **AC:** Net worth = assets + cash + receivables − debts, as of any date.

### 4.11 Financial reports

- Income vs expense by month or pay cycle; spending by category and member; cash flow (in, out, net, by account); net worth over time; budget vs actual; receivables and debts aging
- Every report filters by period, account and member, and converts to the base currency at the stored rate
- CSV export
- **AC:** For any period, opening balance + net cash flow = closing balance across spendable accounts.

### 4.12 Money Between Paydays

Answers: *"How much can we spend per day until money next comes in, without missing a commitment?"*

- **Inputs:** next payday (from pay schedules), spendable balances, committed outflows due before payday (bills, chama, installments, savings set-asides), a safety buffer, and optionally confirmed expected irregular income
- **Outputs:** safe-to-spend, per-day allowance, days left, projected balance on payday, and a shortfall warning with the date cash would run out
- **Conservative by default:** unconfirmed irregular income is never counted
- **No-payday mode** (irregular income only): shows **runway**, meaning days of essential spending covered by current cash
- **AC:** Results match the shared test vectors in `packages/contracts` exactly, on web and Android. The calculation is computed once, in the database.

## 5. Non-functional requirements

| Area | Requirement |
|---|---|
| Correctness | Integer minor-unit money, balanced entries enforced by the database, no floating point anywhere in money paths |
| Performance | Dashboard under 1.5 s on a mid-range Android phone over 3G, for a workspace with 10k transactions |
| Data efficiency | Android payloads paginated; no full-history downloads |
| Localisation | English at launch, with all strings externalised so Swahili can be added without code changes; TZS formatting `TSh 1,250,000`, dates `dd/MM/yyyy` |
| Privacy | Compliant with Tanzania's Personal Data Protection Act, 2022: data export and account deletion |
| Availability | Web on Cloudflare Pages; Android minSdk to be confirmed (target devices from about 2019 onward) |
| Auditability | Posted entries are never edited in place. Corrections void and replace. Every change has an audit trail. |

## 6. Success metrics (first 3 months of use)

- At least 90% of the family's transactions captured (measured against reconciled balances)
- 10% or fewer of transactions left in "needs review" after 7 days
- Every spendable account reconciled at least once per pay cycle
- The family uses Money Between Paydays at least 3 times a week

## 7. Open product questions

Product decisions are recorded in [ROADMAP §4](ROADMAP.md#4-decisions-2026-12-02). Remaining open items are in [ROADMAP §5](ROADMAP.md#5-open-questions).
