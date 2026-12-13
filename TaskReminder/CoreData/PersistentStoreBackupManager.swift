import Foundation
import CoreData

enum PersistentStoreBackupError: LocalizedError {
    case incompatibleStore
    case backupVerificationFailed(String)

    var errorDescription: String? {
        switch self {
        case .incompatibleStore:
            return "The existing TaskReminder database is not compatible with a known model version. It was left unchanged."
        case .backupVerificationFailed(let message):
            return "The pre-upgrade TaskReminder database backup could not be verified: \(message)"
        }
    }
}

struct PersistentStoreBackupManager {
    private let fileManager: FileManager

    init(fileManager: FileManager = .default) {
        self.fileManager = fileManager
    }

    /// Preserve the source database before storing a commitment's own effort estimate.
    @discardableResult
    func createVerifiedPreV8BackupIfNeeded(sourceURL: URL = CoreDataStack.productionStoreURL, now: Date = Date()) throws -> URL? {
        try createVerifiedBackupIfNeeded(sourceURL: sourceURL, now: now, targetVersion: .v8,
            sourceVersions: [.v7, .v6, .v5, .v4, .v3, .v2, .v1], prefix: "TaskReminder-pre-v8")
    }

    /// Preserve the source database before storing explicit manual focus-block placement.
    @discardableResult
    func createVerifiedPreV7BackupIfNeeded(sourceURL: URL = CoreDataStack.productionStoreURL, now: Date = Date()) throws -> URL? {
        try createVerifiedBackupIfNeeded(sourceURL: sourceURL, now: now, targetVersion: .v7,
            sourceVersions: [.v6, .v5, .v4, .v3, .v2, .v1], prefix: "TaskReminder-pre-v7")
    }

    /// Keep a verified, reopenable source store before adding List snapshots to focus events.
    @discardableResult
    func createVerifiedPreV6BackupIfNeeded(
        sourceURL: URL = CoreDataStack.productionStoreURL,
        now: Date = Date()
    ) throws -> URL? {
        try createVerifiedBackupIfNeeded(
            sourceURL: sourceURL, now: now, targetVersion: .v6,
            sourceVersions: [.v5, .v4, .v3, .v2, .v1], prefix: "TaskReminder-pre-v6"
        )
    }

    /// Creates and verifies a snapshot before the additive V5 migration.
    @discardableResult
    func createVerifiedPreV5BackupIfNeeded(
        sourceURL: URL = CoreDataStack.productionStoreURL,
        now: Date = Date()
    ) throws -> URL? {
        try createVerifiedBackupIfNeeded(
            sourceURL: sourceURL, now: now, targetVersion: .v5,
            sourceVersions: [.v4, .v3, .v2, .v1], prefix: "TaskReminder-pre-v5"
        )
    }

    private func createVerifiedBackupIfNeeded(
        sourceURL: URL,
        now: Date,
        targetVersion: CoreDataStack.ModelVersion,
        sourceVersions: [CoreDataStack.ModelVersion],
        prefix: String
    ) throws -> URL? {
        guard fileManager.fileExists(atPath: sourceURL.path) else { return nil }
        let metadata = try NSPersistentStoreCoordinator.metadataForPersistentStore(
            ofType: NSSQLiteStoreType,
            at: sourceURL,
            options: nil
        )
        let targetModel = CoreDataStack.makeManagedObjectModel(version: targetVersion)
        if targetModel.isConfiguration(withName: nil, compatibleWithStoreMetadata: metadata) {
            return nil
        }
        let knownModels = sourceVersions.map { CoreDataStack.makeManagedObjectModel(version: $0) }
            + [CoreDataStack.makeLegacyPreTransferManagedObjectModel()]
        guard let sourceModel = knownModels.first(where: {
            $0.isConfiguration(withName: nil, compatibleWithStoreMetadata: metadata)
        }) else {
            throw PersistentStoreBackupError.incompatibleStore
        }

        let backupDirectory = sourceURL.deletingLastPathComponent()
            .appendingPathComponent("Backups", isDirectory: true)
        try fileManager.createDirectory(at: backupDirectory, withIntermediateDirectories: true)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let backupURL = backupDirectory.appendingPathComponent(
            "\(prefix)-\(formatter.string(from: now)).sqlite"
        )

        let copyingCoordinator = NSPersistentStoreCoordinator(managedObjectModel: sourceModel)
        try copyingCoordinator.replacePersistentStore(
            at: backupURL,
            destinationOptions: nil,
            withPersistentStoreFrom: sourceURL,
            sourceOptions: [NSReadOnlyPersistentStoreOption: true],
            ofType: NSSQLiteStoreType
        )
        do {
            let verifier = NSPersistentStoreCoordinator(managedObjectModel: sourceModel)
            let store = try verifier.addPersistentStore(
                ofType: NSSQLiteStoreType,
                configurationName: nil,
                at: backupURL,
                options: [NSReadOnlyPersistentStoreOption: true]
            )
            try verifier.remove(store)
        } catch {
            throw PersistentStoreBackupError.backupVerificationFailed(error.localizedDescription)
        }
        return backupURL
    }

    /// Creates and verifies a snapshot before the additive V4 migration.
    @discardableResult
    func createVerifiedPreV4BackupIfNeeded(
        sourceURL: URL = CoreDataStack.productionStoreURL,
        now: Date = Date()
    ) throws -> URL? {
        guard fileManager.fileExists(atPath: sourceURL.path) else { return nil }
        let metadata = try NSPersistentStoreCoordinator.metadataForPersistentStore(
            ofType: NSSQLiteStoreType,
            at: sourceURL,
            options: nil
        )
        let v4Model = CoreDataStack.makeManagedObjectModel(version: .v4)
        if v4Model.isConfiguration(withName: nil, compatibleWithStoreMetadata: metadata) {
            return nil
        }
        let knownModels: [NSManagedObjectModel] = [
            CoreDataStack.makeManagedObjectModel(version: .v3),
            CoreDataStack.makeManagedObjectModel(version: .v2),
            CoreDataStack.makeManagedObjectModel(version: .v1),
            CoreDataStack.makeLegacyPreTransferManagedObjectModel()
        ]
        guard let sourceModel = knownModels.first(where: {
            $0.isConfiguration(withName: nil, compatibleWithStoreMetadata: metadata)
        }) else {
            throw PersistentStoreBackupError.incompatibleStore
        }

        let backupDirectory = sourceURL.deletingLastPathComponent()
            .appendingPathComponent("Backups", isDirectory: true)
        try fileManager.createDirectory(at: backupDirectory, withIntermediateDirectories: true)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let backupURL = backupDirectory.appendingPathComponent(
            "TaskReminder-pre-v4-\(formatter.string(from: now)).sqlite"
        )

        let copyingCoordinator = NSPersistentStoreCoordinator(managedObjectModel: sourceModel)
        try copyingCoordinator.replacePersistentStore(
            at: backupURL,
            destinationOptions: nil,
            withPersistentStoreFrom: sourceURL,
            sourceOptions: [NSReadOnlyPersistentStoreOption: true],
            ofType: NSSQLiteStoreType
        )
        do {
            let verifier = NSPersistentStoreCoordinator(managedObjectModel: sourceModel)
            let store = try verifier.addPersistentStore(
                ofType: NSSQLiteStoreType,
                configurationName: nil,
                at: backupURL,
                options: [NSReadOnlyPersistentStoreOption: true]
            )
            try verifier.remove(store)
        } catch {
            throw PersistentStoreBackupError.backupVerificationFailed(error.localizedDescription)
        }
        return backupURL
    }

    /// Creates and reopens a Core Data-aware snapshot before the additive V3 migration. Release 5
    /// normally sees V2, but recognizing V1 lets an older installation roll forward safely too.
    @discardableResult
    func createVerifiedPreV3BackupIfNeeded(
        sourceURL: URL = CoreDataStack.productionStoreURL,
        now: Date = Date()
    ) throws -> URL? {
        guard fileManager.fileExists(atPath: sourceURL.path) else { return nil }
        let metadata = try NSPersistentStoreCoordinator.metadataForPersistentStore(
            ofType: NSSQLiteStoreType,
            at: sourceURL,
            options: nil
        )
        let v3Model = CoreDataStack.makeManagedObjectModel(version: .v3)
        if v3Model.isConfiguration(withName: nil, compatibleWithStoreMetadata: metadata) {
            return nil
        }
        let knownModels = [
            CoreDataStack.makeManagedObjectModel(version: .v2),
            CoreDataStack.makeManagedObjectModel(version: .v1),
            CoreDataStack.makeLegacyPreTransferManagedObjectModel()
        ]
        guard let sourceModel = knownModels.first(where: {
            $0.isConfiguration(withName: nil, compatibleWithStoreMetadata: metadata)
        }) else {
            throw PersistentStoreBackupError.incompatibleStore
        }

        let backupDirectory = sourceURL.deletingLastPathComponent()
            .appendingPathComponent("Backups", isDirectory: true)
        try fileManager.createDirectory(at: backupDirectory, withIntermediateDirectories: true)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let backupURL = backupDirectory.appendingPathComponent(
            "TaskReminder-pre-v3-\(formatter.string(from: now)).sqlite"
        )

        let copyingCoordinator = NSPersistentStoreCoordinator(managedObjectModel: sourceModel)
        try copyingCoordinator.replacePersistentStore(
            at: backupURL,
            destinationOptions: nil,
            withPersistentStoreFrom: sourceURL,
            sourceOptions: [NSReadOnlyPersistentStoreOption: true],
            ofType: NSSQLiteStoreType
        )
        do {
            let verifier = NSPersistentStoreCoordinator(managedObjectModel: sourceModel)
            let store = try verifier.addPersistentStore(
                ofType: NSSQLiteStoreType,
                configurationName: nil,
                at: backupURL,
                options: [NSReadOnlyPersistentStoreOption: true]
            )
            try verifier.remove(store)
        } catch {
            throw PersistentStoreBackupError.backupVerificationFailed(error.localizedDescription)
        }
        return backupURL
    }

    /// Creates a Core Data-aware snapshot before the first V1 -> V2 migration. If the
    /// source is new, absent, or already V2-compatible, this is a no-op.
    @discardableResult
    func createVerifiedPreV2BackupIfNeeded(
        sourceURL: URL = CoreDataStack.productionStoreURL,
        now: Date = Date()
    ) throws -> URL? {
        guard fileManager.fileExists(atPath: sourceURL.path) else { return nil }

        let metadata = try NSPersistentStoreCoordinator.metadataForPersistentStore(
            ofType: NSSQLiteStoreType,
            at: sourceURL,
            options: nil
        )
        let v2Model = CoreDataStack.makeManagedObjectModel(version: .v2)
        if v2Model.isConfiguration(withName: nil, compatibleWithStoreMetadata: metadata) {
            return nil
        }
        let v1Models = [
            CoreDataStack.makeManagedObjectModel(version: .v1),
            CoreDataStack.makeLegacyPreTransferManagedObjectModel()
        ]
        guard let sourceModel = v1Models.first(where: {
            $0.isConfiguration(withName: nil, compatibleWithStoreMetadata: metadata)
        }) else {
            throw PersistentStoreBackupError.incompatibleStore
        }

        let backupDirectory = sourceURL.deletingLastPathComponent()
            .appendingPathComponent("Backups", isDirectory: true)
        try fileManager.createDirectory(
            at: backupDirectory,
            withIntermediateDirectories: true
        )

        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let backupURL = backupDirectory
            .appendingPathComponent("TaskReminder-pre-v2-\(formatter.string(from: now)).sqlite")

        let copyingCoordinator = NSPersistentStoreCoordinator(managedObjectModel: sourceModel)
        try copyingCoordinator.replacePersistentStore(
            at: backupURL,
            destinationOptions: nil,
            withPersistentStoreFrom: sourceURL,
            sourceOptions: [NSReadOnlyPersistentStoreOption: true],
            ofType: NSSQLiteStoreType
        )

        do {
            let verifier = NSPersistentStoreCoordinator(managedObjectModel: sourceModel)
            let store = try verifier.addPersistentStore(
                ofType: NSSQLiteStoreType,
                configurationName: nil,
                at: backupURL,
                options: [NSReadOnlyPersistentStoreOption: true]
            )
            try verifier.remove(store)
        } catch {
            throw PersistentStoreBackupError.backupVerificationFailed(
                error.localizedDescription
            )
        }
        return backupURL
    }
}

extension PersistentStoreBackupManager {
    /// A verified copy of the current store in Backups, before a data change that isn't a model
    /// upgrade. Returns nil when there is no store yet.
    @discardableResult
    func createVerifiedSnapshot(sourceURL: URL = CoreDataStack.productionStoreURL, now: Date = Date(),
                                prefix: String) throws -> URL? {
        let fileManager = FileManager.default
        guard fileManager.fileExists(atPath: sourceURL.path) else { return nil }
        let metadata = try NSPersistentStoreCoordinator.metadataForPersistentStore(
            ofType: NSSQLiteStoreType, at: sourceURL, options: nil)
        let model = CoreDataStack.makeManagedObjectModel(version: CoreDataStack.currentModelVersion)
        guard model.isConfiguration(withName: nil, compatibleWithStoreMetadata: metadata) else {
            throw PersistentStoreBackupError.incompatibleStore
        }
        let directory = sourceURL.deletingLastPathComponent().appendingPathComponent("Backups", isDirectory: true)
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let backupURL = directory.appendingPathComponent("\(prefix)-\(formatter.string(from: now)).sqlite")
        let copier = NSPersistentStoreCoordinator(managedObjectModel: model)
        try copier.replacePersistentStore(at: backupURL, destinationOptions: nil, withPersistentStoreFrom: sourceURL,
                                          sourceOptions: [NSReadOnlyPersistentStoreOption: true], ofType: NSSQLiteStoreType)
        do {
            let verifier = NSPersistentStoreCoordinator(managedObjectModel: model)
            let store = try verifier.addPersistentStore(ofType: NSSQLiteStoreType, configurationName: nil, at: backupURL,
                                                        options: [NSReadOnlyPersistentStoreOption: true])
            try verifier.remove(store)
        } catch {
            throw PersistentStoreBackupError.backupVerificationFailed(error.localizedDescription)
        }
        return backupURL
    }
}
