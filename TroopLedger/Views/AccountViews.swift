import SwiftUI
import SwiftData

struct AccountListView: View {
    @Environment(\.modelContext) private var modelContext
    @Query(sort: \AccountRecord.name) private var accounts: [AccountRecord]
    @Query private var transactions: [LedgerTransaction]
    @Query private var reconciliations: [ReconciliationRecord]
    @Query private var depositBatches: [DepositBatchRecord]
    @Query private var spreadsheetImports: [GeneralSpreadsheetImportRecord]
    @State private var showingNewAccount = false
    @State private var accountToEdit: AccountRecord?
    @State private var accountMessage: String?
    @State private var pendingDeletion: AccountRecord?

    var body: some View {
        Group {
            if accounts.isEmpty {
                VStack(spacing: 16) {
                    EmptyMessage(title: "No accounts", message: "Add the troop checking account, Cash on Hand, or Undeposited Funds to begin.", systemImage: "building.columns")
                    Button("Create Undeposited Funds Account", systemImage: "tray.full") {
                        createUndepositedFundsAccount()
                    }
                }
            } else {
                List {
                    // One pass over the register instead of a full scan per account row per render.
                    let balances = FinanceEngine.bookBalances(accounts: accounts, transactions: transactions)
                    ForEach(accounts) { account in
                        Button {
                            accountToEdit = account
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 4) {
                                    HStack {
                                        Text(account.name).font(.headline)
                                        if account.kind == .undepositedFunds {
                                            Label("Awaiting deposit", systemImage: "tray.full")
                                                .font(.caption2)
                                                .foregroundStyle(.orange)
                                        }
                                        if !account.isActive {
                                            Text("Inactive")
                                                .font(.caption2.weight(.semibold))
                                                .padding(.horizontal, 6)
                                                .padding(.vertical, 2)
                                                .background(Color.secondary.opacity(0.16), in: Capsule())
                                        }
                                    }
                                    Text([account.kind.rawValue, account.institution].filter { !$0.isEmpty }.joined(separator: " • "))
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                    if account.holdsBankNumbers && account.hasBankNumbers {
                                        Text(BankNumbers.summary(for: account))
                                            .font(.caption.monospacedDigit())
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                Spacer()
                                MoneyText(cents: balances[account.id] ?? account.openingBalanceCents)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                    .onDelete(perform: deleteAccounts)
                    if UndepositedFundsService.existingAccount(in: accounts) == nil {
                        Section("Funds Awaiting Deposit") {
                            Button("Create Undeposited Funds Account", systemImage: "tray.full") {
                                createUndepositedFundsAccount()
                            }
                            Text("Use this holding account for cash and checks received but not yet included in a bank deposit. It remains separate from Cash on Hand.")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
        .pageToolbar(title: "Accounts") {
            Button("Add Account", systemImage: "plus") { showingNewAccount = true }
        }
        .sheet(isPresented: $showingNewAccount) { AccountFormView() }
        .sheet(item: $accountToEdit) { AccountFormView(account: $0) }
        .confirmationDialog(
            "Delete this account?",
            isPresented: Binding(get: { pendingDeletion != nil }, set: { if !$0 { pendingDeletion = nil } }),
            titleVisibility: .visible,
            presenting: pendingDeletion
        ) { account in
            Button("Delete \(account.name)", role: .destructive) { deleteAccount(account) }
            Button("Cancel", role: .cancel) { pendingDeletion = nil }
        } message: { account in
            Text("\(account.name) has no transactions and will be removed permanently.")
        }
        .alert("Accounts", isPresented: Binding(
            get: { accountMessage != nil }, set: { if !$0 { accountMessage = nil } }
        )) { Button("OK") { accountMessage = nil } } message: { Text(accountMessage ?? "") }
    }

    private func createUndepositedFundsAccount() {
        do {
            _ = try UndepositedFundsService.createAccount(in: modelContext)
        } catch {
            accountMessage = error.localizedDescription
        }
    }

    private func deleteAccounts(at offsets: IndexSet) {
        guard let index = offsets.first else { return }
        let account = accounts[index]
        guard RecordDeletionPolicy.canDeleteAccount(
            account.id,
            transactions: transactions,
            reconciliations: reconciliations,
            depositBatches: depositBatches,
            spreadsheetImports: spreadsheetImports
        ) else {
            accountMessage = "This account is referenced by transactions, reconciliations, deposit batches, or import history and cannot be deleted. Mark it inactive instead."
            return
        }
        pendingDeletion = account
    }

    private func deleteAccount(_ account: AccountRecord) {
        do {
            AuditLogger.record(
                .delete,
                recordType: "Account",
                recordID: account.id,
                summary: "Deleted account \(account.name)",
                details: AuditLogger.details([
                    ("Type", account.kind.rawValue),
                    ("Institution", account.institution),
                    ("Opening balance", Money.currency(cents: account.openingBalanceCents)),
                ]),
                in: modelContext
            )
            modelContext.delete(account)
            pendingDeletion = nil
            try modelContext.save()
        } catch {
            accountMessage = "The account could not be deleted: \(error.localizedDescription)"
        }
    }
}

struct AccountFormView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    @Query(sort: \AccountRecord.name) private var accounts: [AccountRecord]
    @Query private var reconciliations: [ReconciliationRecord]
    @Query private var transactions: [LedgerTransaction]
    @Query private var depositBatches: [DepositBatchRecord]
    private let account: AccountRecord?
    @State private var name: String
    @State private var institution: String
    @State private var kind: AccountKind
    @State private var openingBalance: String
    @State private var isActive: Bool
    @State private var notes: String
    @State private var accountNumber: String
    @State private var routingNumber: String
    @State private var errorMessage: String?
    @State private var isSaving = false

    init(account: AccountRecord? = nil) {
        self.account = account
        _name = State(initialValue: account?.name ?? "")
        _institution = State(initialValue: account?.institution ?? "")
        _kind = State(initialValue: account?.kind ?? .checking)
        _openingBalance = State(initialValue: Money.editableString(cents: account?.openingBalanceCents ?? 0))
        _isActive = State(initialValue: account?.isActive ?? true)
        _notes = State(initialValue: account?.notes ?? "")
        _accountNumber = State(initialValue: account?.accountNumber ?? "")
        _routingNumber = State(initialValue: account?.routingNumber ?? "")
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Account") {
                    TextField("Name", text: $name)
                    TextField("Bank or institution", text: $institution)
                    Picker("Type", selection: $kind) {
                        ForEach(AccountKind.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .disabled(kindIsLocked)
                    if kindIsLocked {
                        Text("The account type is fixed once transactions or deposit batches reference this account, because cash, Undeposited Funds, and bank balances are reported differently.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    if kind == .undepositedFunds {
                        Text("This holding account is for cash and checks awaiting a bank deposit. TroopLedger permits one Undeposited Funds account and reports it separately from Cash on Hand.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    AmountField(title: "Opening balance", text: $openingBalance, allowsNegative: true)
                        .disabled(openingBalanceIsLocked)
                    if let issue = Money.cents(from: openingBalance).flatMap({ Self.openingBalanceIssue(kind: kind, cents: $0) }) {
                        Label(issue, systemImage: "exclamationmark.triangle.fill")
                            .font(.footnote)
                            .foregroundStyle(.red)
                    }
                    if openingBalanceIsLocked {
                        Text("The opening balance is fixed because this account has completed reconciliations. Record a future-dated adjustment instead of rewriting locked history.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    Toggle("Active", isOn: $isActive)
                }
                if kind.holdsBankNumbers {
                    Section {
                        TextField("Routing number", text: $routingNumber)
                            .font(.body.monospacedDigit())
                            .numericKeyboard()
                        if let issue = BankNumbers.routingNumberIssue(routingNumber) {
                            Label(issue, systemImage: "exclamationmark.triangle.fill")
                                .font(.footnote)
                                .foregroundStyle(.orange)
                        }
                        TextField("Account number", text: $accountNumber)
                            .font(.body.monospacedDigit())
                            .numericKeyboard()
                    } header: {
                        Text("Deposit Slip Details")
                    } footer: {
                        Text("Shown on the Accounts list and when preparing a bank deposit, so the numbers are at hand when filling out a deposit slip.")
                    }
                }
                Section("Notes") { TextField("Optional notes", text: $notes, axis: .vertical) }
            }
            .formStyle(.grouped)
            .navigationTitle(account == nil ? "New Account" : "Edit Account")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Save", action: save).disabled(!canSave || isSaving) }
            }
        }
        .frame(minWidth: 420, minHeight: 420)
        .alert("Account", isPresented: Binding(
            get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } }
        )) { Button("OK") { errorMessage = nil } } message: { Text(errorMessage ?? "") }
    }

    private var canSave: Bool {
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, let cents = Money.cents(from: openingBalance) else { return false }
        return openingBalanceIsLocked || Self.openingBalanceIssue(kind: kind, cents: cents) == nil
    }

    /// A cash box or Undeposited Funds cannot hold less than nothing. Every later receipt and payout is checked
    /// against that rule, but the form let a holding account start out overdrawn through its opening balance.
    static func openingBalanceIssue(kind: AccountKind, cents: Int64) -> String? {
        guard cents < 0, kind == .cash || kind == .undepositedFunds else { return nil }
        return "\(kind.rawValue) cannot open with a negative balance. Cash boxes and Undeposited Funds only hold money that was received."
    }
    private var openingBalanceIsLocked: Bool {
        guard let account else { return false }
        return !ReconciliationPolicy.canEditOpeningBalance(account, reconciliations: reconciliations)
    }
    /// Changing an account's type after it holds activity silently re-classifies cash (for example turning the
    /// Undeposited Funds holding account into a bank account), so it is frozen once anything references it.
    private var kindIsLocked: Bool {
        guard let account else { return false }
        return transactions.contains { $0.accountID == account.id }
            || depositBatches.contains { $0.undepositedFundsAccountID == account.id || $0.destinationAccountID == account.id }
    }

    private func snapshot(_ record: AccountRecord) -> [(String, String)] {
        [
            ("Name", record.name),
            ("Institution", record.institution),
            ("Type", record.kind.rawValue),
            ("Opening balance", Money.currency(cents: record.openingBalanceCents)),
            ("Active", record.isActive ? "Yes" : "No"),
            ("Notes", record.notes),
            // The audit log is exported and printed, so it records only the last digits of the account number.
            ("Routing number", record.routingNumber),
            ("Account number", BankNumbers.masked(record.accountNumber)),
        ]
    }

    private func save() {
        // A second click during the sheet's dismissal re-entered save() and created the account twice.
        guard !isSaving, canSave, let cents = Money.cents(from: openingBalance) else { return }
        isSaving = true
        defer { if errorMessage != nil { isSaving = false } }
        do {
            try UndepositedFundsService.validateUnique(kind: kind, editingAccountID: account?.id, accounts: accounts)
            let record = account ?? AccountRecord(name: name)
            let before = account.map(snapshot)
            record.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
            record.institution = institution.trimmingCharacters(in: .whitespacesAndNewlines)
            if !kindIsLocked { record.kind = kind }
            if !openingBalanceIsLocked {
                record.openingBalanceCents = cents
            }
            record.isActive = isActive
            record.notes = notes.trimmingCharacters(in: .whitespacesAndNewlines)
            if kind.holdsBankNumbers {
                record.routingNumber = BankNumbers.normalized(routingNumber)
                record.accountNumber = BankNumbers.normalized(accountNumber)
            }
            let isNew = account == nil
            if isNew { modelContext.insert(record) }
            AuditLogger.record(
                isNew ? .create : .edit,
                recordType: "Account",
                recordID: record.id,
                summary: "\(isNew ? "Created" : "Edited") account \(record.name)",
                details: AuditLogger.details([
                    ("Type", record.kind.rawValue),
                    ("Institution", record.institution),
                    ("Opening balance", Money.currency(cents: record.openingBalanceCents)),
                    ("Active", record.isActive ? "Yes" : "No"),
                ] + (before.map { AuditLogger.changes(from: $0, to: snapshot(record)) } ?? [])),
                in: modelContext
            )
            try modelContext.save()
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

enum BankNumbers {
    /// Drops spaces and other stray whitespace pasted from a bank statement.
    static func normalized(_ value: String) -> String {
        value.filter { !$0.isWhitespace }
    }

    /// "••••1234" — enough to tell accounts apart in the audit log without recording the full number.
    static func masked(_ value: String) -> String {
        guard value.count > 4 else { return value }
        return "••••" + value.suffix(4)
    }

    static func summary(for account: AccountRecord) -> String {
        [
            account.routingNumber.isEmpty ? nil : "Routing \(account.routingNumber)",
            account.accountNumber.isEmpty ? nil : "Acct \(account.accountNumber)",
        ].compactMap { $0 }.joined(separator: " • ")
    }

    /// A soft warning only: US ABA routing numbers are nine digits with a 3-7-1 weighted checksum.
    static func routingNumberIssue(_ value: String) -> String? {
        let digits = normalized(value)
        guard !digits.isEmpty else { return nil }
        let values = digits.compactMap(\.wholeNumberValue)
        guard values.count == 9, digits.count == 9 else { return "US routing numbers are nine digits." }
        let weights = [3, 7, 1, 3, 7, 1, 3, 7, 1]
        let sum = zip(values, weights).reduce(0) { $0 + $1.0 * $1.1 }
        return sum % 10 == 0 ? nil : "This routing number fails the bank checksum. Double-check it against a check or statement."
    }
}

/// Routing and account numbers for the deposit slip, each selectable and copyable.
struct BankDepositNumbersRows: View {
    let account: AccountRecord

    var body: some View {
        if account.holdsBankNumbers {
            if account.hasBankNumbers {
                if !account.routingNumber.isEmpty { row("Routing number", account.routingNumber) }
                if !account.accountNumber.isEmpty { row("Account number", account.accountNumber) }
            } else {
                Text("No routing or account number recorded for \(account.name). Add them under Accounts.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func row(_ title: String, _ value: String) -> some View {
        LabeledContent(title) {
            HStack(spacing: 8) {
                Text(value)
                    .font(.body.monospacedDigit())
                    .textSelection(.enabled)
                Button("Copy \(title)", systemImage: "doc.on.doc") { Clipboard.copy(value) }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
            }
        }
    }
}

enum Clipboard {
    static func copy(_ string: String) {
        #if os(macOS)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(string, forType: .string)
        #else
        UIPasteboard.general.string = string
        #endif
    }
}

private extension View {
    @ViewBuilder
    func numericKeyboard() -> some View {
        #if os(iOS)
        keyboardType(.numberPad)
        #else
        self
        #endif
    }
}
