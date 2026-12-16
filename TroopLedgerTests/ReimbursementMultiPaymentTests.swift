import XCTest
import SwiftData
@testable import TroopLedger

/// A reimbursement paid by more than one ledger entry: for example a $212 check plus a $148 offsetting entry
/// for sale proceeds the requester kept, against a $360 request.
final class ReimbursementMultiPaymentTests: XCTestCase {
    private struct Fixture {
        let context: ModelContext
        let account: AccountRecord
        let requester: PersonRecord
        let request: ReimbursementRequest
        let check: LedgerTransaction
        let offset: LedgerTransaction
    }

    @MainActor
    private func makeFixture() throws -> Fixture {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let context = ModelContext(container)
        let account = AccountRecord(name: "Checking")
        let requester = PersonRecord(firstName: "Heather", lastName: "Leader", role: .leader)
        let purchaseDate = Date(timeIntervalSince1970: 1_791_000_000)
        let request = ReimbursementRequest(
            requesterPersonID: requester.id,
            purchaseDate: purchaseDate,
            purpose: "Chocolate bars",
            category: "Fundraising Expense",
            amountCents: 36_000
        )
        let check = LedgerTransaction(accountID: account.id, date: purchaseDate.addingTimeInterval(86_400), direction: .expense, amountCents: 21_200, payee: "Heather Leader", category: "Fundraising Expense")
        check.checkNumber = "132"
        check.personID = requester.id
        let offset = LedgerTransaction(accountID: account.id, date: purchaseDate.addingTimeInterval(2 * 86_400), direction: .expense, amountCents: 14_800, payee: "Heather Leader", category: "Fundraising Expense")
        context.insert(account)
        context.insert(requester)
        context.insert(request)
        context.insert(check)
        context.insert(offset)
        try context.save()
        try ReimbursementService.review(request, approve: true, reviewerName: "Treasurer", notes: "Invoice reviewed", in: context)
        return Fixture(context: context, account: account, requester: requester, request: request, check: check, offset: offset)
    }

    func testLinkedTransactionIDsKeepTheFirstPaymentInTheOriginalField() {
        let request = ReimbursementRequest(requesterPersonID: nil, purchaseDate: Date(), purpose: "Supplies", category: "Supplies", amountCents: 1_000)
        let first = UUID(), second = UUID(), third = UUID()
        request.linkedTransactionIDs = [first, second, first, third]
        XCTAssertEqual(request.linkedTransactionID, first)
        XCTAssertEqual(request.linkedTransactionIDs, [first, second, third])
        XCTAssertTrue(request.isPaid(by: third))
        request.linkedTransactionIDs = []
        XCTAssertNil(request.linkedTransactionID)
        XCTAssertEqual(request.additionalLinkedTransactionIDsRaw, "")
    }

    @MainActor
    func testSeveralExpensesThatTotalTheRequestMarkItPaid() throws {
        let fixture = try makeFixture()
        try ReimbursementService.linkExistingPayments(
            for: fixture.request,
            transactionIDs: [fixture.offset.id, fixture.check.id],
            in: fixture.context
        )
        XCTAssertEqual(fixture.request.status, .paid)
        XCTAssertEqual(fixture.request.linkedTransactionIDs, [fixture.check.id, fixture.offset.id])
        XCTAssertEqual(fixture.request.linkedTransactionID, fixture.check.id)
        XCTAssertEqual(fixture.request.paymentReference, "132")
        XCTAssertEqual(fixture.request.paymentDate, fixture.offset.date)

        // Both entries are now fixed money records.
        XCTAssertThrowsError(try LinkedTransactionPolicy.validateEdit(
            of: fixture.offset,
            newAccountID: fixture.offset.accountID,
            newDirection: .expense,
            newAmountCents: 10_000,
            reimbursements: [fixture.request],
            memberEntries: []
        )) { error in
            XCTAssertEqual(error as? LinkedTransactionValidationError, .linkedToReimbursement)
        }

        let report = ReimbursementApprovalReportService.makeReport(
            requests: [fixture.request],
            attachments: [],
            transactions: [fixture.check, fixture.offset],
            people: [fixture.requester],
            auditEntries: [],
            policy: DisbursementControlPolicy(isEnabled: false)
        )
        let row = try XCTUnwrap(report.rows.first)
        XCTAssertFalse(row.issues.contains { $0.kind == .transaction }, "\(row.issues)")
        XCTAssertEqual(row.linkedTransactionIDs, [fixture.check.id, fixture.offset.id])

        // Losing one of the entries is reported.
        let partialReport = ReimbursementApprovalReportService.makeReport(
            requests: [fixture.request],
            attachments: [],
            transactions: [fixture.check],
            people: [fixture.requester],
            auditEntries: [],
            policy: DisbursementControlPolicy(isEnabled: false)
        )
        XCTAssertTrue(partialReport.rows.first?.issues.contains { $0.message.contains("cannot be found") } == true)
    }

    @MainActor
    func testExpensesThatDoNotTotalTheRequestAreRejected() throws {
        let fixture = try makeFixture()
        let short = LedgerTransaction(accountID: fixture.account.id, date: fixture.check.date, direction: .expense, amountCents: 8_800, payee: "Heather Leader", category: "Fundraising Expense")
        fixture.context.insert(short)
        try fixture.context.save()

        XCTAssertThrowsError(try ReimbursementService.linkExistingPayments(
            for: fixture.request,
            transactionIDs: [fixture.check.id, short.id],
            in: fixture.context
        )) { error in
            XCTAssertEqual(error as? ReimbursementError, .paymentTotalMismatch(linkedCents: 30_000, requestCents: 36_000))
        }
        XCTAssertThrowsError(try ReimbursementService.linkExistingPayment(
            for: fixture.request,
            transactionID: fixture.check.id,
            in: fixture.context
        )) { error in
            XCTAssertEqual(error as? ReimbursementError, .transactionMismatch)
        }
        XCTAssertEqual(fixture.request.status, .approved)
        XCTAssertNil(fixture.request.linkedTransactionID)
    }

    @MainActor
    func testAnExpenseAlreadyPayingAnotherRequestCannotBeReused() throws {
        let fixture = try makeFixture()
        let other = ReimbursementRequest(requesterPersonID: fixture.requester.id, purchaseDate: fixture.request.purchaseDate, purpose: "Other", category: "Supplies", amountCents: 50_000)
        other.status = .paid
        other.linkedTransactionIDs = [UUID(), fixture.offset.id]
        fixture.context.insert(other)
        try fixture.context.save()

        XCTAssertThrowsError(try ReimbursementService.linkExistingPayments(
            for: fixture.request,
            transactionIDs: [fixture.check.id, fixture.offset.id],
            in: fixture.context
        )) { error in
            XCTAssertEqual(error as? ReimbursementError, .transactionAlreadyLinked)
        }
        XCTAssertEqual(fixture.request.status, .approved)
    }

    @MainActor
    func testAnIncomeEntryCannotPayAReimbursement() throws {
        let fixture = try makeFixture()
        let income = LedgerTransaction(accountID: fixture.account.id, date: fixture.check.date, direction: .income, amountCents: 14_800, payee: "Heather Leader", category: "Fundraising")
        fixture.context.insert(income)
        try fixture.context.save()
        XCTAssertThrowsError(try ReimbursementService.linkExistingPayments(
            for: fixture.request,
            transactionIDs: [fixture.check.id, income.id],
            in: fixture.context
        )) { error in
            XCTAssertEqual(error as? ReimbursementError, .transactionMismatch)
        }
    }
}
