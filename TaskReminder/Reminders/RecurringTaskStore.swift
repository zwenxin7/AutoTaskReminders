import Combine
import Foundation

struct RecurringReminderCreation: Sendable {
    let title: String
    let listID: String
    let dueDate: DateComponents
    let previousReference: RecurringTaskNativeReference?
    let wasCommitted: Bool
}

protocol RecurringReminderWriting: Sendable {
    func ensureRecurringReminder(
        _ creation: RecurringReminderCreation,
        record: @escaping @MainActor @Sendable (RecurringTaskNativeReference, Bool) throws -> Void
    ) async throws -> ReminderSnapshot?
}

@MainActor
final class RecurringTaskStore: ObservableObject {
    static let shared = RecurringTaskStore(fileURL: CoreDataStack.shared.configuredStoreURL.map {
        $0.deletingLastPathComponent().appendingPathComponent("RecurringTasks.json")
    })

    @Published private(set) var rules: [RecurringTaskRule] = []
    @Published private(set) var errors: [UUID: String] = [:]
    @Published private(set) var storageError: String?
    @Published private(set) var activeRuleID: UUID?

    private let fileURL: URL?
    private var isLoaded = false

    init(fileURL: URL? = nil) {
        self.fileURL = fileURL
    }

    func load() {
        guard !isLoaded else { return }
        do {
            if let fileURL {
                do {
                    let saved = try JSONDecoder().decode([RecurringTaskRule].self, from: Data(contentsOf: fileURL))
                    guard saved.allSatisfy(\.hasValidSettings), Set(saved.map(\.id)).count == saved.count else {
                        throw RecurringTaskError.invalidRule
                    }
                    rules = saved
                } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
                    rules = []
                }
            }
            isLoaded = true
            storageError = nil
        } catch {
            storageError = "Recurring tasks could not be loaded. \(error.localizedDescription)"
        }
    }

    func preview(_ draft: RecurringTaskRule, original: RecurringTaskRule?, asOf now: Date = Date()) throws -> RecurringTaskRule {
        let existing = rules.first { $0.id == draft.id }
        guard original == nil || existing != nil else { throw RecurringTaskError.ruleMissing }
        var updated = existing ?? draft
        if existing != nil { updated.enqueueReleased(asOf: now) }
        try updated.saveSettings(draft, replacing: original, asOf: now)
        return updated
    }

    func save(_ draft: RecurringTaskRule, original: RecurringTaskRule?, asOf now: Date = Date()) throws {
        guard activeRuleID != draft.id else { throw RecurringTaskError.ruleBusy }
        try persistReplacing(preview(draft, original: original, asOf: now))
    }

    func remove(_ id: UUID) throws {
        guard activeRuleID != id else { throw RecurringTaskError.ruleBusy }
        try persist(rules.filter { $0.id != id })
        errors.removeValue(forKey: id)
    }

    var unpreparedReminderIDs: Set<String> {
        Set(rules.flatMap { $0.pending.compactMap { $0.nativeReference?.id } })
    }

    func reconcile(
        using writer: any RecurringReminderWriting,
        asOf now: Date = Date(),
        prepareMetadata: (ReminderSnapshot, RecurringTaskClassification) throws -> Void
    ) async -> [String] {
        guard activeRuleID == nil else { return [] }
        load()
        if let storageError { return [storageError] }

        var messages: [String] = []
        for id in rules.map(\.id) {
            guard var rule = rules.first(where: { $0.id == id }) else { continue }
            guard !rule.pending.isEmpty || (rule.nextReleaseDay.map { $0 <= now } ?? false) else { continue }
            activeRuleID = id
            defer { activeRuleID = nil }
            do {
                rule.enqueueReleased(asOf: now)
                try persistReplacing(rule)
                while let occurrence = rule.pending.first {
                    let request = RecurringReminderCreation(
                        title: rule.title, listID: rule.listID, dueDate: occurrence.dueDateComponents(in: rule.calendar),
                        previousReference: occurrence.nativeReference, wasCommitted: occurrence.isCommitted
                    )
                    let reminder = try await writer.ensureRecurringReminder(request) { [self] reference, committed in
                        guard var current = rules.first(where: { $0.id == id }) else {
                            throw RecurringTaskError.ruleMissing
                        }
                        current.record(reference, committed: committed)
                        try persistReplacing(current)
                    }
                    // The receipt callback may have updated the rule while EventKit was active.
                    // Retire the occurrence only after native and local metadata are durable.
                    guard let current = rules.first(where: { $0.id == id }) else { break }
                    if let reminder {
                        try prepareMetadata(reminder, current.pending.first?.initialClassification ?? rule.classification)
                    }
                    rule = current
                    rule.finishOldestOccurrence()
                    try persistReplacing(rule)
                }
                errors.removeValue(forKey: id)
            } catch {
                let detail = error.localizedDescription
                errors[id] = detail
                messages.append("Recurring task “\(rule.title)” could not be added. \(detail)")
            }
        }
        return messages
    }

    private func persistReplacing(_ rule: RecurringTaskRule) throws {
        var updated = rules
        if let index = updated.firstIndex(where: { $0.id == rule.id }) {
            guard updated[index] != rule else { return }
            updated[index] = rule
        } else {
            updated.append(rule)
        }
        try persist(updated)
    }

    private func persist(_ updated: [RecurringTaskRule]) throws {
        guard isLoaded else { throw RecurringTaskError.invalidRule }
        if let fileURL {
            try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            try JSONEncoder().encode(updated).write(to: fileURL, options: .atomic)
        }
        rules = updated
    }
}
