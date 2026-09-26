# SPEC — Let the memo stay editable on a locked transaction

**Status:** implemented 2026-09-26 (1.6). Open questions resolved: memo only (category deferred); "Memo amended <date>" shown in the locked view from the audit log; the 2025-07-29 backfill is done by hand in the new field.
**Raised:** 2026-09-26, by Dom, out of the Troop 13 bank reconciliation
**Scope:** small. One routing change, one restricted editor, one audit entry.

---

## The problem, as it actually happened

The July 2025 reconciliation could not identify a $300.00 ACH to Mayflower Council dated 2025-07-29, ref `5E2660B572`. It went in as an accepted adjustment carrying the memo:

> Unidentified charge ref 5E2660B572 — query council

The treasurer emailed the council on 2026-09-24. The answer came back on 2026-09-26: it is the deposit for summer camp at Camp Squanto, 2026 season.

**There is now no way to record that answer on the transaction.** The period is locked through 2026-08-31, so the record is read-only.

## Why this is a design bug and not a one-off

The reconciliation workflow *manufactures* this collision. It writes open questions into the memo field by design — "query council," "confirm it went through," "still not cashed" — and then locks the period. The answers arrive by mail, by phone, or from a treasurer's memory, always later. So the app reliably seals the only field meant to hold the answer before the answer exists.

Every treasurer using this will hit it: outstanding checks, unidentified ACHs, pending council queries.

## Current behavior

- `PeriodLocking.isLocked(_:reconciliations:)` in `TroopLedger/Services/FinanceEngine.swift` (enum begins line 475) is purely date-based: locked when the transaction's date is on or before the account's latest reconciliation statement date.
- `TransactionFormView` in `TroopLedger/Views/TransactionViews.swift` (around line 649) routes a locked transaction to `LockedTransactionView` instead of `TransactionEditorView`. The lock is all-or-nothing on the record, so the memo freezes with the amount and the date.
- `LockedTransactionView` (line 1081) displays the memo read-only and offers one remedy: **Create Adjustment**, with the footer "The adjustment will be linked to this record and must use a date after the locked period."

## Why the two existing escape hatches do not reach it

1. **An adjustment cannot carry the correction.** `TransactionEditorView.canSave` (line 940) requires `Money.cents(from: amount).map { $0 > 0 } == true`. A zero-dollar adjustment is unsaveable, so there is no way to post a documentation-only correction. Confirmed by Dom, who tried it, and by the code.
2. **There is no unlock path.** Every `modelContext.delete` / `context.delete` / `.delete(` call in `TroopLedger/` was enumerated on 2026-09-26 — seventeen of them — and none removes a `ReconciliationRecord`. The only code that would is `DataResetService`, which wipes everything. Since `PeriodLocking.latestLockDate` derives from the maximum statement date across reconciliation records, nothing short of deleting or re-dating a record lowers the lock, and nothing does either.

So the answer to a question the app itself posed cannot be recorded anywhere in the app.

## Proposed change

**A locked transaction's memo becomes editable. Everything else stays locked.**

The principle: the lock protects *history* — what money moved, when, between whom. A memo is *documentation*, not history. Freezing it buys no integrity and costs the record its explanation.

Smallest implementation that does this:

1. In `LockedTransactionView`, replace the read-only Memo section with an editable `TextField`/`TextEditor` plus a Save action. Do not build a second editor and do not change `TransactionFormView`'s routing — the locked view stays the locked view, it just gains one writable field.
2. On save, set `transaction.memo` and `transaction.modifiedAt` (the property exists on `LedgerTransaction`, `TroopLedger/Models/LedgerModels.swift` line 564).
3. **Write an `AuditLogEntry` via `AuditLogger.record(...)`**, in the shape `PeopleViews.swift` already uses (see lines 259, 477, 648) with `AuditLogger.changes(from:to:)` carrying the before and after memo. This is what makes the edit safe: the memo becomes amendable but never quietly amendable.
4. Keep the **Create Adjustment** button exactly where it is. A memo edit is not a substitute for a financial correction and the view should continue to offer both.

## Non-goals — these must stay locked

Amount, date, account, direction, payee, check/reference number, cleared status, `reconciledAt`, `reconciliationID`, `isAdjustment`, `adjustsTransactionID`. Nothing that feeds a balance, a tie-out, or the reconciliation chain may become editable. If implementing this requires touching `PeriodLocking`, stop — the change belongs in the view, not in the lock rule.

## Tests

- A transaction dated inside a locked period: memo edit saves; amount, date, account and cleared status remain unreachable in the UI.
- A memo edit on a locked transaction writes exactly one `AuditLogEntry` carrying the old and new text.
- `FinanceEngine` balances, the cleared balance, and every existing reconciliation tie-out are unchanged by a memo edit. Add an assertion for this — it is the property the whole change rests on.
- A transaction in an unlocked period still routes to `TransactionEditorView` and is fully editable, unchanged.
- `PeriodLocking.isLocked` behavior is unchanged. Existing tests in `TroopLedgerTests/FinanceEngineTests.swift` and `TenthRoundServiceTests.swift` should pass untouched.

## Open questions for Dom

1. **Category as well as memo?** A camp deposit filed as `Registration` is correct under this troop's convention, but a miscategorised locked transaction has the same no-remedy problem. Category feeds budget reporting, so it is a real decision rather than an obvious yes. Deferred here; memo only.
2. **Should the edited memo show that it was amended?** For example appending nothing to the text but showing "Memo amended 2026-09-26" in the locked view, read from the audit entry. Cleaner than mutating the memo text itself.
3. **Backfill the first case?** The 2025-07-29 record should end up reading something like `Camp Squanto summer camp deposit, 2026 season (ACH ref 5E2660B572)`.

## Context files

- `~/Documents/SQPN/Reference/troop-13-banking-sources.md` — the reconciliation's state, the settled questions, and the open ones.
- `~/Documents/TroopLedger Reconciliations/Checking Account 2025-07-31 report.md` — the report that raised the question.
