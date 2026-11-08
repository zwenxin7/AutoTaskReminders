import Foundation

public struct QueuedWatchCommand: Codable, Equatable, Sendable, Identifiable {
    public enum State: String, Codable, Sendable {
        case waitingForUpload
        case awaitingMacConfirmation
        case needsReview
    }

    public var id: UUID { command.id }
    public let command: WatchCommand
    public fileprivate(set) var state: State
    public fileprivate(set) var uploadAttempts: Int
    public fileprivate(set) var lastError: String?
}

/// Each successful mutation is durable before it becomes observable in memory.
/// Uploading does not remove a command; only the Mac's applied result does.
public actor WatchCommandOutbox {
    private struct Document: Codable {
        var version = 1
        var entries: [QueuedWatchCommand]
    }

    private let fileURL: URL
    private var entries: [QueuedWatchCommand]

    public init(fileURL: URL) throws {
        self.fileURL = fileURL
        if FileManager.default.fileExists(atPath: fileURL.path) {
            let document = try JSONDecoder().decode(Document.self, from: Data(contentsOf: fileURL))
            guard document.version == 1 else {
                throw WatchProtocolError.unsupportedOutboxVersion(document.version)
            }
            guard Set(document.entries.map(\.id)).count == document.entries.count else {
                throw WatchProtocolError.duplicateCommandID
            }
            for entry in document.entries { try entry.command.validate() }
            self.entries = document.entries
        } else {
            self.entries = []
        }
    }

    public func pendingCommands() -> [QueuedWatchCommand] { entries }

    public func enqueue(_ command: WatchCommand) throws {
        try command.validate()
        if let existing = entries.first(where: { $0.id == command.id }) {
            guard existing.command == command else { throw WatchProtocolError.duplicateCommandID }
            return
        }
        var updated = entries
        updated.append(QueuedWatchCommand(command: command, state: .waitingForUpload,
                                          uploadAttempts: 0, lastError: nil))
        try persist(updated)
    }

    @discardableResult
    public func markUploaded(commandID: UUID) throws -> Bool {
        guard let index = entries.firstIndex(where: { $0.id == commandID }),
              entries[index].state != .needsReview else { return false }
        var updated = entries
        updated[index].state = .awaitingMacConfirmation
        updated[index].uploadAttempts += 1
        updated[index].lastError = nil
        try persist(updated)
        return true
    }

    @discardableResult
    public func recordUploadFailure(commandID: UUID, message: String) throws -> Bool {
        guard let index = entries.firstIndex(where: { $0.id == commandID }),
              entries[index].state != .needsReview else { return false }
        var updated = entries
        updated[index].state = .waitingForUpload
        updated[index].uploadAttempts += 1
        updated[index].lastError = message
        try persist(updated)
        return true
    }

    @discardableResult
    public func receive(_ result: WatchCommandResult) throws -> Bool {
        guard let index = entries.firstIndex(where: { $0.id == result.commandID }) else { return false }
        var updated = entries
        switch result.outcome {
        case .applied(let revision):
            guard revision >= entries[index].command.baseRevision else {
                throw WatchProtocolError.invalidAcknowledgementRevision
            }
            updated.remove(at: index)
        case .conflict(_, let reason), .rejected(let reason):
            updated[index].state = .needsReview
            updated[index].lastError = reason
        }
        try persist(updated)
        return true
    }

    private func persist(_ updated: [QueuedWatchCommand]) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let encoded = try encoder.encode(Document(entries: updated))
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(),
                                                 withIntermediateDirectories: true)
        try encoded.write(to: fileURL, options: .atomic)
        entries = updated
    }
}
