import CloudKit
import Foundation
import Security

/// A private, account-scoped plan document. Each block merges independently; CloudKit's
/// change tag makes the read/merge/write safe when two clients start from the same snapshot.
@MainActor
final class PhonePlanCloud {
    enum Failure: LocalizedError {
        case unavailable, differentAccount, invalidDocument, tooLarge
        var errorDescription: String? {
            switch self {
            case .unavailable: return "iCloud plan sync is unavailable for this build or account."
            case .differentAccount: return "The iCloud account has changed. Plan sync is paused to protect the previous account’s data."
            case .invalidDocument: return "The iCloud plan data could not be read. Local plans were kept."
            case .tooLarge: return "The iCloud plan document is too large to save. Local plans were kept."
            }
        }
    }

    static var entitledContainer: String? {
        guard let expected = Bundle.main.object(forInfoDictionaryKey: "TaskReminderPlanContainer") as? String,
              expected.hasPrefix("iCloud.") else { return nil }
        #if os(macOS)
        guard let task = SecTaskCreateFromSelf(nil),
              let names = SecTaskCopyValueForEntitlement(task, "com.apple.developer.icloud-container-identifiers" as CFString, nil) as? [String],
              let services = SecTaskCopyValueForEntitlement(task, "com.apple.developer.icloud-services" as CFString, nil) as? [String],
              services.contains("CloudKit"), names.contains(expected) else { return nil }
        #endif
        return expected
    }

    struct Download {
        let account: String
        let record: CKRecord
        let entries: [String: PhonePlanReplica.Entry]
    }

    private let container: CKContainer
    private let id = CKRecord.ID(recordName: "taskreminder-plan-v1")
    private let limit = 650_000
    init(container: String) { self.container = CKContainer(identifier: container) }

    func download(account expected: String?) async throws -> Download {
        guard try await container.accountStatus() == .available else { throw Failure.unavailable }
        let account = try await container.userRecordID().recordName
        if let expected, account != expected { throw Failure.differentAccount }
        do {
            let record = try await container.privateCloudDatabase.record(for: id)
            guard let data = record["plans"] as? Data, data.count <= limit,
                  let entries = try? JSONDecoder().decode([String: PhonePlanReplica.Entry].self, from: data),
                  entries.allSatisfy({ id, entry in
                      if case let .plan(plan) = entry {
                          return id == plan.id && !id.isEmpty && !plan.task.externalID.isEmpty &&
                              (10...1_500).contains(plan.time.minutes) && plan.time.start.timeIntervalSinceReferenceDate.isFinite
                      }
                      return !id.isEmpty
                  }) else { throw Failure.invalidDocument }
            return Download(account: account, record: record, entries: entries)
        } catch let error as CKError where error.code == .unknownItem {
            return Download(account: account, record: CKRecord(recordType: "TaskReminderPlans", recordID: id), entries: [:])
        }
    }

    func upload(_ entries: [String: PhonePlanReplica.Entry], basedOn incoming: Download) async throws {
        guard try await container.userRecordID().recordName == incoming.account else { throw Failure.differentAccount }
        let data = try JSONEncoder().encode(entries)
        guard data.count <= limit else { throw Failure.tooLarge }
        incoming.record["plans"] = data as NSData
        let result = try await container.privateCloudDatabase.modifyRecords(
            saving: [incoming.record], deleting: [], savePolicy: .ifServerRecordUnchanged, atomically: true
        )
        guard let saved = result.saveResults[incoming.record.recordID] else { throw Failure.invalidDocument }
        _ = try saved.get()
    }
}
