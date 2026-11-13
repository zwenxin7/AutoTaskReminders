import Foundation

/// Relationships are app data, not user-facing Apple Reminders notes. This file is local
/// to this Mac; it deliberately does not claim to provide cross-device synchronization.
final class TaskHierarchyStore: @unchecked Sendable {
    struct Record: Codable, Equatable, Sendable {
        var hierarchy: TaskHierarchyMetadata
        var externalIdentifier: String?
        var calendarIdentifier: String?
        var sourceIdentifier: String?
        var userNotes: String?
        var renderedNotes: String?
        var summary: String?
        // Retain both sides of a pending native write so retrying after a crash/save failure
        // recognizes whichever notes representation actually reached EventKit.
        var previousPresentation: TaskHierarchyNotes.Presentation? = nil
    }

    static let shared: TaskHierarchyStore = {
        // Incidental singleton access in tests must never open the user's metadata file.
        let environment = ProcessInfo.processInfo.environment
        if ProcessInfo.processInfo.processName.lowercased().contains("xctest") ||
            environment["XCTestConfigurationFilePath"] != nil || environment["XCTestBundlePath"] != nil {
            return TaskHierarchyStore(fileURL: nil)
        }
        return TaskHierarchyStore(fileURL: CoreDataStack.productionStoreURL
            .deletingLastPathComponent().appendingPathComponent("TaskHierarchy.json"))
    }()

    private let fileURL: URL?
    // ReminderStore serializes EventKit, but injected instances can share this file store.
    private let lock = NSLock()
    private var records: [String: Record]?

    init(fileURL: URL?) { self.fileURL = fileURL }

    func record(for reminderID: String, externalIdentifier: String? = nil,
                calendarIdentifier: String? = nil, sourceIdentifier: String? = nil) throws -> Record? {
        lock.lock()
        defer { lock.unlock() }
        let values = try load()
        if let exact = values[reminderID] { return exact }
        // A full account refresh can change local IDs. Never guess by title or by an
        // ambiguous external ID (copied/shared reminders may have the same external ID).
        guard let externalIdentifier, !externalIdentifier.isEmpty,
              let calendarIdentifier, let sourceIdentifier else { return nil }
        let matches = values.values.filter {
            $0.externalIdentifier == externalIdentifier && $0.calendarIdentifier == calendarIdentifier &&
                $0.sourceIdentifier == sourceIdentifier
        }
        guard matches.count == 1 else { return nil }
        return matches.first
    }

    func save(_ record: Record, for reminderID: String) throws {
        lock.lock()
        defer { lock.unlock() }
        guard !reminderID.isEmpty, record.hierarchy.order.isFinite,
              record.hierarchy.parentID != record.hierarchy.id else { throw TaskHierarchyError.invalidRelationship }
        var values = try load()
        guard values[reminderID] != record else { return }
        values[reminderID] = record
        if let fileURL {
            try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            try JSONEncoder().encode(values).write(to: fileURL, options: .atomic)
        }
        // Publish only after the atomic write succeeds. A failed/corrupt file never becomes empty.
        records = values
    }

    /// Commit recovery data before the caller changes native notes. Keeping both note states
    /// makes EventKit commit failure/retry safe without ever using hidden text or the URL field.
    func stage(_ hierarchy: TaskHierarchyMetadata, presentation: TaskHierarchyNotes.Presentation,
               for reminderID: String, notes: String?, externalIdentifier: String? = nil,
               calendarIdentifier: String? = nil, sourceIdentifier: String? = nil) throws {
        let previous = try record(for: reminderID, externalIdentifier: externalIdentifier,
                                  calendarIdentifier: calendarIdentifier, sourceIdentifier: sourceIdentifier)
        let recovery = presentation.notes == notes ? nil : TaskHierarchyNotes.previousPresentation(
            in: notes, previous: previous, userNotes: presentation.userNotes)
        try save(Record(hierarchy: hierarchy, externalIdentifier: externalIdentifier,
            calendarIdentifier: calendarIdentifier, sourceIdentifier: sourceIdentifier,
            userNotes: presentation.userNotes, renderedNotes: presentation.notes,
            summary: presentation.summary, previousPresentation: recovery), for: reminderID)
    }

    private func load() throws -> [String: Record] {
        if let records { return records }
        guard let fileURL else { records = [:]; return [:] }
        do {
            let decoded = try JSONDecoder().decode([String: Record].self, from: Data(contentsOf: fileURL))
            guard decoded.values.allSatisfy({ $0.hierarchy.order.isFinite &&
                $0.hierarchy.parentID != $0.hierarchy.id }) else { throw TaskHierarchyError.invalidRelationship }
            records = decoded
            return decoded
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            records = [:]
            return [:]
        }
    }
}

extension TaskHierarchyNotes {
    struct Presentation: Codable, Equatable, Sendable {
        var userNotes: String?
        var notes: String?
        var summary: String?
    }

    /// Only a decoded legacy block or a previously recorded summary belongs to the app.
    /// A user's own “所属任务：” line is never interpreted as relationship data.
    static func presentation(_ value: TaskHierarchyMetadata, in notes: String?,
                             previous: TaskHierarchyStore.Record?) throws -> Presentation {
        var userNotes = notes
        if let notes, let range = managedRange(in: notes) {
            guard read(notes) != nil else { throw TaskHierarchyError.invalidNotes }
            var text = notes
            var removal = range
            // The legacy writer appended two separators; remove those only for its trailing block.
            if range.upperBound == text.endIndex, text[..<range.lowerBound].hasSuffix("\n\n") {
                removal = text.index(range.lowerBound, offsetBy: -2)..<range.upperBound
            }
            text.removeSubrange(removal)
            userNotes = text.isEmpty ? nil : text
        } else if notes?.contains(opening) == true || notes?.contains(closing) == true ||
                    notes?.contains("[TaskReminder linkage v") == true {
            throw TaskHierarchyError.invalidNotes
        } else if let previous, notes == previous.renderedNotes {
            userNotes = previous.userNotes
        } else if let prior = previous?.previousPresentation, notes == prior.notes {
            userNotes = prior.userNotes
        } else if let summary = [previous?.summary, previous?.previousPresentation?.summary]
                    .compactMap({ $0 }).first(where: { notes?.contains($0) == true }), let notes,
                  let range = notes.range(of: summary),
                  notes.range(of: summary, range: range.upperBound..<notes.endIndex) == nil,
                  (range.lowerBound == notes.startIndex || notes[notes.index(before: range.lowerBound)] == "\n"),
                  (range.upperBound == notes.endIndex || notes[range.upperBound] == "\n") {
            // External edits are retained byte for byte; only our known, unique summary is removed.
            var text = notes
            text.removeSubrange(range)
            userNotes = text.isEmpty ? nil : text
        }
        let summary: String?
        if value.parentID != nil {
            let title = value.parentTitle?.components(separatedBy: .newlines).joined(separator: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            summary = "所属任务：\(title.flatMap { $0.isEmpty ? nil : $0 } ?? "名称待同步")"
        } else { summary = nil }
        let rendered = summary.map { (userNotes?.isEmpty == false ? userNotes! + "\n\n" : "") + $0 } ?? userNotes
        return Presentation(userNotes: userNotes, notes: rendered, summary: summary)
    }

    static func previousPresentation(in notes: String?, previous: TaskHierarchyStore.Record?,
                                     userNotes: String?) -> Presentation? {
        guard let previous else { return nil }
        let current = Presentation(userNotes: previous.userNotes, notes: previous.renderedNotes,
                                   summary: previous.summary)
        let candidates = [current, previous.previousPresentation].compactMap { $0 }
        if let exact = candidates.first(where: { $0.notes == notes }) { return exact }
        if let summary = candidates.compactMap(\.summary).first(where: { notes?.contains($0) == true }) {
            return Presentation(userNotes: userNotes, notes: notes, summary: summary)
        }
        return nil
    }

    private static func managedRange(in notes: String) -> Range<String.Index>? {
        guard let start = notes.range(of: opening + "\n"),
              let end = notes.range(of: "\n" + closing, range: start.upperBound..<notes.endIndex),
              notes.range(of: opening, range: start.upperBound..<notes.endIndex) == nil,
              notes.range(of: closing, range: end.upperBound..<notes.endIndex) == nil else { return nil }
        return start.lowerBound..<end.upperBound
    }
}
