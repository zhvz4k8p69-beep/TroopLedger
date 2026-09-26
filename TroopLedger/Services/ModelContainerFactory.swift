import CoreData
import Foundation
import SwiftData

enum ModelContainerFactory {
    static let modelTypes: [any PersistentModel.Type] = [
        FundraiserRecord.self,
        FundraiserProductRecord.self,
        FundraiserActivityRecord.self,
        TroopProfileRecord.self,
        AccountRecord.self,
        LedgerCategoryRecord.self,
        OperatingBudgetRecord.self,
        BudgetLineRecord.self,
        LedgerTransaction.self,
        DepositBatchRecord.self,
        DepositAllocationRecord.self,
        ReimbursementRequest.self,
        DisbursementControlSettings.self,
        ReimbursementAttachment.self,
        FamilyRecord.self,
        RecurringChargeBatchRecord.self,
        RecurringChargeAllocationRecord.self,
        PersonRecord.self,
        MemberLedgerEntry.self,
        RegistrationRecord.self,
        EventRecord.self,
        EventFeeScheduleRecord.self,
        EventParticipant.self,
        EventCloseoutRecord.self,
        EventCloseoutAllocationRecord.self,
        EventFinancialEntry.self,
        CashReceiptRecord.self,
        ReconciliationRecord.self,
        ImportRecord.self,
        GeneralSpreadsheetImportRecord.self,
        ScoutbookImportRecord.self,
        ExternalCalendarSubscription.self,
        AuditLogEntry.self,
    ]

    /// Opens the on-disk store. A failure (corrupt store, migration error, full disk) used to `fatalError`,
    /// which put the app into a crash loop with no explanation; callers now receive the error and can show it.
    static func openCloudContainer() -> Result<ModelContainer, Error> {
        let schema = Schema(modelTypes)
        let configuration = ModelConfiguration(
            "TroopLedger",
            schema: schema,
            isStoredInMemoryOnly: false,
            cloudKitDatabase: .automatic
        )
        return Result { try ModelContainer(for: schema, configurations: configuration) }
    }

    static func makeInMemoryContainer() throws -> ModelContainer {
        let schema = Schema(modelTypes)
        let configuration = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        return try ModelContainer(for: schema, configurations: configuration)
    }

#if DEBUG
    static let cloudKitContainerID = "iCloud.com.bettnet.TroopLedger"

    /// Defines every record type in the container's **Development** schema from the model, with no data.
    /// SwiftData creates record types lazily as it exports records, so a type that never held a row (or a
    /// field added later) is missing, and Production never auto-creates anything: a Developer ID build whose
    /// export touches a missing type fails every export with a partial failure and silently stops syncing.
    /// Run after every model change, then Deploy Schema Changes to Production in the CloudKit Console before
    /// shipping. Uses a throwaway store; the real ledger is never opened (opening it from a Debug build would
    /// export it to Development and mark it uploaded, hiding it from Production).
    static func initializeDevelopmentSchema() throws {
        guard let model = NSManagedObjectModel.makeManagedObjectModel(for: modelTypes) else {
            throw CocoaError(.featureUnsupported)
        }
        let container = NSPersistentCloudKitContainer(name: "TroopLedgerSchema", managedObjectModel: model)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("TroopLedgerSchema-\(UUID().uuidString).sqlite")
        defer {
            for suffix in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: url.path + suffix) }
        }
        let description = NSPersistentStoreDescription(url: url)
        description.cloudKitContainerOptions = NSPersistentCloudKitContainerOptions(containerIdentifier: cloudKitContainerID)
        description.setOption(true as NSNumber, forKey: NSPersistentHistoryTrackingKey)
        container.persistentStoreDescriptions = [description]
        var loadError: Error?
        container.loadPersistentStores { _, error in loadError = error }
        if let loadError { throw loadError }
        try container.initializeCloudKitSchema(options: [])
    }
#endif
}
