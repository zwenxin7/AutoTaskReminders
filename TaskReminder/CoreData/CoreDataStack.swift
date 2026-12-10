import Foundation
import CoreData

final class CoreDataStack {
    enum ModelVersion: String, CaseIterable, Sendable {
        case v1 = "TaskReminderModelV1"
        case v2 = "TaskReminderModelV2"
        case v3 = "TaskReminderModelV3"
        case v4 = "TaskReminderModelV4"
        case v5 = "TaskReminderModelV5"
        case v6 = "TaskReminderModelV6"
        case v7 = "TaskReminderModelV7"
        case v8 = "TaskReminderModelV8"
    }

    enum StoreLocation: Equatable, Sendable {
        case production
        case inMemory
        case sqlite(URL)
    }

    struct Configuration: Equatable, Sendable {
        var storeLocation: StoreLocation
        var modelVersion: ModelVersion
        var migrateAutomatically: Bool
        var inferMappingAutomatically: Bool

        static let production = Configuration(
            storeLocation: .production,
            modelVersion: CoreDataStack.currentModelVersion,
            migrateAutomatically: true,
            inferMappingAutomatically: true
        )

        static func inMemory(modelVersion: ModelVersion = CoreDataStack.currentModelVersion) -> Configuration {
            Configuration(
                storeLocation: .inMemory,
                modelVersion: modelVersion,
                migrateAutomatically: false,
                inferMappingAutomatically: false
            )
        }

        static func sqlite(
            at url: URL,
            modelVersion: ModelVersion = CoreDataStack.currentModelVersion,
            migrateAutomatically: Bool = true,
            inferMappingAutomatically: Bool = true
        ) -> Configuration {
            Configuration(
                storeLocation: .sqlite(url),
                modelVersion: modelVersion,
                migrateAutomatically: migrateAutomatically,
                inferMappingAutomatically: inferMappingAutomatically
            )
        }

        static func temporarySQLite(
            identifier: UUID = UUID(),
            modelVersion: ModelVersion = CoreDataStack.currentModelVersion
        ) -> Configuration {
            let url = FileManager.default.temporaryDirectory
                .appendingPathComponent("TaskReminder-\(identifier.uuidString).sqlite")
            return .sqlite(at: url, modelVersion: modelVersion)
        }
    }

    enum PreparationError: LocalizedError {
        case storeNotReady

        var errorDescription: String? {
            switch self {
            case .storeNotReady:
                return "The Core Data persistent store has not finished loading."
            }
        }
    }

    static let modelName = "TaskReminder"
    static let currentModelVersion: ModelVersion = .v8
    static var productionStoreURL: URL {
        NSPersistentContainer.defaultDirectoryURL()
            .appendingPathComponent("\(modelName).sqlite")
    }

    /// Unit tests must never be able to open the XCTest process's Application Support store.
    /// Individual persistence tests inject temporary SQLite stores when they need file-backed
    /// behavior; all incidental singleton access is isolated in memory.
    static let shared = CoreDataStack(
        configuration: isRunningUnitTests ? .inMemory() : .production
    )

    private static var isRunningUnitTests: Bool {
        let environment = ProcessInfo.processInfo.environment
        if environment["XCTestConfigurationFilePath"] != nil ||
            environment["XCTestBundlePath"] != nil ||
            environment["SWIFT_TESTING_ENABLED"] != nil {
            return true
        }
        if ProcessInfo.processInfo.processName.lowercased().contains("xctest") {
            return true
        }
        return Bundle.allBundles.contains { $0.bundlePath.hasSuffix(".xctest") }
    }

    let configuration: Configuration
    let configuredStoreURL: URL?

    private enum PreparationState {
        case idle
        case loading([CheckedContinuation<Void, Error>])
        case ready
        case failed(Error)
    }

    private let preparationLock = NSLock()
    private var preparationState: PreparationState = .idle
    private let container: NSPersistentContainer

    init(configuration: Configuration = .production) {
        self.configuration = configuration
        let model = Self.makeManagedObjectModel(version: configuration.modelVersion)
        let container = NSPersistentContainer(
            name: Self.modelName,
            managedObjectModel: model
        )

        let description: NSPersistentStoreDescription
        switch configuration.storeLocation {
        case .production:
            let url = Self.productionStoreURL
            configuredStoreURL = url
            description = NSPersistentStoreDescription(url: url)
        case .inMemory:
            configuredStoreURL = nil
            description = NSPersistentStoreDescription()
            description.type = NSInMemoryStoreType
        case .sqlite(let url):
            configuredStoreURL = url
            description = NSPersistentStoreDescription(url: url)
        }

        description.shouldMigrateStoreAutomatically = configuration.migrateAutomatically
        description.shouldInferMappingModelAutomatically = configuration.inferMappingAutomatically
        // Preserve the legacy synchronous access behavior for callers that have not yet
        // moved to prepare(), while allowing prepare() to report the actual load result.
        description.shouldAddStoreAsynchronously = false
        container.persistentStoreDescriptions = [description]
        container.viewContext.automaticallyMergesChangesFromParent = true
        container.viewContext.mergePolicy = NSMergeByPropertyObjectTrumpMergePolicy
        self.container = container
    }

    var persistentContainer: NSPersistentContainer {
        startPreparationIfNeeded()
        return container
    }

    var isPrepared: Bool {
        preparationLock.lock()
        defer { preparationLock.unlock() }
        if case .ready = preparationState { return true }
        return false
    }

    var preparationFailure: Error? {
        preparationLock.lock()
        defer { preparationLock.unlock() }
        if case .failed(let error) = preparationState { return error }
        return nil
    }

    /// Loads the configured store exactly once. Every concurrent caller observes the
    /// same success or failure, and a failed store is never silently replaced or deleted.
    func prepare() async throws {
        try await withCheckedThrowingContinuation { continuation in
            var shouldStart = false
            preparationLock.lock()
            switch preparationState {
            case .idle:
                preparationState = .loading([continuation])
                shouldStart = true
            case .loading(var continuations):
                continuations.append(continuation)
                preparationState = .loading(continuations)
            case .ready:
                preparationLock.unlock()
                continuation.resume()
                return
            case .failed(let error):
                preparationLock.unlock()
                continuation.resume(throwing: error)
                return
            }
            preparationLock.unlock()

            if shouldStart {
                loadPersistentStore()
            }
        }
    }

    func createManagedObjectModel() -> NSManagedObjectModel {
        Self.makeManagedObjectModel(version: Self.currentModelVersion)
    }

    func createManagedObjectModel(version: ModelVersion) -> NSManagedObjectModel {
        Self.makeManagedObjectModel(version: version)
    }

    func createV1ManagedObjectModel() -> NSManagedObjectModel {
        Self.makeManagedObjectModel(version: .v1)
    }

    func createV2ManagedObjectModel() -> NSManagedObjectModel {
        Self.makeManagedObjectModel(version: .v2)
    }

    func createV3ManagedObjectModel() -> NSManagedObjectModel {
        Self.makeManagedObjectModel(version: .v3)
    }

    static func makeManagedObjectModel(version: ModelVersion = currentModelVersion) -> NSManagedObjectModel {
        let model = NSManagedObjectModel()
        
        let reminderMetadataEntity = NSEntityDescription()
        reminderMetadataEntity.name = "ReminderMetadata"
        reminderMetadataEntity.managedObjectClassName = "ReminderMetadataEntity"
        
        let reminderIDAttr = NSAttributeDescription()
        reminderIDAttr.name = "reminderID"
        reminderIDAttr.attributeType = .stringAttributeType
        reminderIDAttr.isOptional = false
        
        let customPriorityAttr = NSAttributeDescription()
        customPriorityAttr.name = "customPriority"
        customPriorityAttr.attributeType = .stringAttributeType
        customPriorityAttr.isOptional = true
        
        let categoryAttr = NSAttributeDescription()
        categoryAttr.name = "category"
        categoryAttr.attributeType = .stringAttributeType
        categoryAttr.isOptional = true
        
        let durationAttr = NSAttributeDescription()
        durationAttr.name = "durationMinutes"
        durationAttr.attributeType = .integer64AttributeType
        durationAttr.isOptional = false
        durationAttr.defaultValue = 30
        
        let difficultyAttr = NSAttributeDescription()
        difficultyAttr.name = "difficulty"
        difficultyAttr.attributeType = .integer64AttributeType
        difficultyAttr.isOptional = false
        difficultyAttr.defaultValue = 5
        
        let progressAttr = NSAttributeDescription()
        progressAttr.name = "progress"
        progressAttr.attributeType = .doubleAttributeType
        progressAttr.isOptional = false
        progressAttr.defaultValue = 0.0

        let progressSegmentsDataAttr = NSAttributeDescription()
        progressSegmentsDataAttr.name = "progressSegmentsData"
        progressSegmentsDataAttr.attributeType = .binaryDataAttributeType
        progressSegmentsDataAttr.isOptional = true
        
        let statusAttr = NSAttributeDescription()
        statusAttr.name = "status"
        statusAttr.attributeType = .stringAttributeType
        statusAttr.isOptional = false
        statusAttr.defaultValue = "pending"
        
        let createdAtAttr = NSAttributeDescription()
        createdAtAttr.name = "createdAt"
        createdAtAttr.attributeType = .dateAttributeType
        createdAtAttr.isOptional = false
        
        let lastModifiedAttr = NSAttributeDescription()
        lastModifiedAttr.name = "lastModifiedAt"
        lastModifiedAttr.attributeType = .dateAttributeType
        lastModifiedAttr.isOptional = false
        
        reminderMetadataEntity.properties = [
            reminderIDAttr, customPriorityAttr, categoryAttr,
            durationAttr, difficultyAttr, progressAttr, progressSegmentsDataAttr, statusAttr,
            createdAtAttr, lastModifiedAttr
        ]
        
        if version == .v5 || version == .v6 || version == .v7 || version == .v8 {
            let assessment = NSAttributeDescription()
            assessment.name = "priorityAssessmentData"
            assessment.attributeType = .binaryDataAttributeType
            assessment.isOptional = true
            reminderMetadataEntity.properties.append(assessment)
        }

        let habitEntity = NSEntityDescription()
        habitEntity.name = "HabitEntity"
        habitEntity.managedObjectClassName = "HabitEntityMO"
        
        let idAttr = NSAttributeDescription()
        idAttr.name = "id"
        idAttr.attributeType = .UUIDAttributeType
        idAttr.isOptional = false
        
        let nameAttr = NSAttributeDescription()
        nameAttr.name = "name"
        nameAttr.attributeType = .stringAttributeType
        nameAttr.isOptional = false
        
        let categoryRawAttr = NSAttributeDescription()
        categoryRawAttr.name = "categoryRaw"
        categoryRawAttr.attributeType = .stringAttributeType
        categoryRawAttr.isOptional = false
        
        let frequencyDataAttr = NSAttributeDescription()
        frequencyDataAttr.name = "frequencyData"
        frequencyDataAttr.attributeType = .binaryDataAttributeType
        frequencyDataAttr.isOptional = false
        
        let startMinAttr = NSAttributeDescription()
        startMinAttr.name = "preferredTimeStartMinutes"
        startMinAttr.attributeType = .integer64AttributeType
        startMinAttr.isOptional = false
        startMinAttr.defaultValue = 1200
        
        let endMinAttr = NSAttributeDescription()
        endMinAttr.name = "preferredTimeEndMinutes"
        endMinAttr.attributeType = .integer64AttributeType
        endMinAttr.isOptional = false
        endMinAttr.defaultValue = 1260
        
        let habitDurationAttr = NSAttributeDescription()
        habitDurationAttr.name = "durationMinutes"
        habitDurationAttr.attributeType = .integer64AttributeType
        habitDurationAttr.isOptional = false
        habitDurationAttr.defaultValue = 30
        
        let streakAttr = NSAttributeDescription()
        streakAttr.name = "currentStreak"
        streakAttr.attributeType = .integer64AttributeType
        streakAttr.isOptional = false
        streakAttr.defaultValue = 0
        
        let longestStreakAttr = NSAttributeDescription()
        longestStreakAttr.name = "longestStreak"
        longestStreakAttr.attributeType = .integer64AttributeType
        longestStreakAttr.isOptional = false
        longestStreakAttr.defaultValue = 0
        
        let totalCompAttr = NSAttributeDescription()
        totalCompAttr.name = "totalCompletions"
        totalCompAttr.attributeType = .integer64AttributeType
        totalCompAttr.isOptional = false
        totalCompAttr.defaultValue = 0
        
        let lastCompletedAttr = NSAttributeDescription()
        lastCompletedAttr.name = "lastCompletedDate"
        lastCompletedAttr.attributeType = .dateAttributeType
        lastCompletedAttr.isOptional = true
        
        let completionsAttr = NSAttributeDescription()
        completionsAttr.name = "completions"
        completionsAttr.attributeType = .binaryDataAttributeType
        completionsAttr.isOptional = true
        
        let archivedAttr = NSAttributeDescription()
        archivedAttr.name = "isArchived"
        archivedAttr.attributeType = .booleanAttributeType
        archivedAttr.isOptional = false
        archivedAttr.defaultValue = false
        
        let habitCreatedAtAttr = NSAttributeDescription()
        habitCreatedAtAttr.name = "createdAt"
        habitCreatedAtAttr.attributeType = .dateAttributeType
        habitCreatedAtAttr.isOptional = false
        
        habitEntity.properties = [
            idAttr, nameAttr, categoryRawAttr, frequencyDataAttr,
            startMinAttr, endMinAttr, habitDurationAttr,
            streakAttr, longestStreakAttr, totalCompAttr,
            lastCompletedAttr, completionsAttr,
            archivedAttr, habitCreatedAtAttr
        ]

        let quickTodoEntity = NSEntityDescription()
        quickTodoEntity.name = "QuickTodoEntity"
        quickTodoEntity.managedObjectClassName = "QuickTodoEntityMO"

        let quickTodoIDAttr = NSAttributeDescription()
        quickTodoIDAttr.name = "id"
        quickTodoIDAttr.attributeType = .UUIDAttributeType
        quickTodoIDAttr.isOptional = false

        let quickTodoTitleAttr = NSAttributeDescription()
        quickTodoTitleAttr.name = "title"
        quickTodoTitleAttr.attributeType = .stringAttributeType
        quickTodoTitleAttr.isOptional = false

        let quickTodoCreatedAtAttr = NSAttributeDescription()
        quickTodoCreatedAtAttr.name = "createdAt"
        quickTodoCreatedAtAttr.attributeType = .dateAttributeType
        quickTodoCreatedAtAttr.isOptional = false

        let quickTodoCompletedAtAttr = NSAttributeDescription()
        quickTodoCompletedAtAttr.name = "completedAt"
        quickTodoCompletedAtAttr.attributeType = .dateAttributeType
        quickTodoCompletedAtAttr.isOptional = true

        let quickTodoArchivedAtAttr = NSAttributeDescription()
        quickTodoArchivedAtAttr.name = "archivedAt"
        quickTodoArchivedAtAttr.attributeType = .dateAttributeType
        quickTodoArchivedAtAttr.isOptional = true

        let quickTodoCalendarEventIDAttr = NSAttributeDescription()
        quickTodoCalendarEventIDAttr.name = "calendarEventID"
        quickTodoCalendarEventIDAttr.attributeType = .stringAttributeType
        quickTodoCalendarEventIDAttr.isOptional = true

        let quickTodoSourceReminderIDAttr = NSAttributeDescription()
        quickTodoSourceReminderIDAttr.name = "sourceReminderID"
        quickTodoSourceReminderIDAttr.attributeType = .stringAttributeType
        quickTodoSourceReminderIDAttr.isOptional = true

        let quickTodoSourceCleanupPendingAttr = NSAttributeDescription()
        quickTodoSourceCleanupPendingAttr.name = "sourceReminderCleanupPending"
        quickTodoSourceCleanupPendingAttr.attributeType = .booleanAttributeType
        quickTodoSourceCleanupPendingAttr.isOptional = true

        quickTodoEntity.properties = [
            quickTodoIDAttr, quickTodoTitleAttr, quickTodoCreatedAtAttr,
            quickTodoCompletedAtAttr, quickTodoArchivedAtAttr,
            quickTodoCalendarEventIDAttr, quickTodoSourceReminderIDAttr,
            quickTodoSourceCleanupPendingAttr
        ]

        let behaviorEventEntity = NSEntityDescription()
        behaviorEventEntity.name = "BehaviorEventEntity"
        behaviorEventEntity.managedObjectClassName = "BehaviorEventEntityMO"

        func behaviorAttribute(
            _ name: String,
            _ type: NSAttributeType,
            optional: Bool = false,
            defaultValue: Any? = nil
        ) -> NSAttributeDescription {
            let attribute = NSAttributeDescription()
            attribute.name = name
            attribute.attributeType = type
            attribute.isOptional = optional
            attribute.defaultValue = defaultValue
            return attribute
        }

        behaviorEventEntity.properties = [
            behaviorAttribute("id", .UUIDAttributeType),
            behaviorAttribute("typeRaw", .stringAttributeType),
            behaviorAttribute("occurredAt", .dateAttributeType),
            behaviorAttribute("itemID", .stringAttributeType),
            behaviorAttribute("itemKindRaw", .stringAttributeType),
            behaviorAttribute("title", .stringAttributeType),
            behaviorAttribute("difficulty", .integer64AttributeType, optional: true),
            behaviorAttribute("priorityRaw", .stringAttributeType, optional: true),
            behaviorAttribute("categoryRaw", .stringAttributeType, optional: true),
            behaviorAttribute("estimatedMinutes", .integer64AttributeType, optional: true),
            behaviorAttribute("progressBefore", .doubleAttributeType, optional: true),
            behaviorAttribute("progressAfter", .doubleAttributeType, optional: true),
            behaviorAttribute("creditedProgress", .doubleAttributeType, defaultValue: 0.0),
            behaviorAttribute("activeSeconds", .doubleAttributeType, optional: true),
            behaviorAttribute("sourceRaw", .stringAttributeType),
            behaviorAttribute("dedupeKey", .stringAttributeType, optional: true)
        ]
        if version == .v6 || version == .v7 || version == .v8 {
            behaviorEventEntity.properties += [
                behaviorAttribute("reminderListIdentifier", .stringAttributeType, optional: true),
                behaviorAttribute("reminderListName", .stringAttributeType, optional: true)
            ]
        }

        var entities = [
            reminderMetadataEntity,
            habitEntity,
            quickTodoEntity,
            behaviorEventEntity
        ]

        if version != .v1 {
            behaviorEventEntity.properties.append(
                behaviorAttribute("completionCorrelationID", .UUIDAttributeType, optional: true)
            )

            let syncOperationEntity = NSEntityDescription()
            syncOperationEntity.name = "SyncOperationEntity"
            syncOperationEntity.managedObjectClassName = NSStringFromClass(NSManagedObject.self)

            func syncAttribute(
                _ name: String,
                _ type: NSAttributeType,
                optional: Bool = false,
                defaultValue: Any? = nil
            ) -> NSAttributeDescription {
                let attribute = NSAttributeDescription()
                attribute.name = name
                attribute.attributeType = type
                attribute.isOptional = optional
                attribute.defaultValue = defaultValue
                return attribute
            }

            syncOperationEntity.properties = [
                syncAttribute("id", .UUIDAttributeType),
                syncAttribute("coalescingKey", .stringAttributeType),
                syncAttribute("targetID", .stringAttributeType),
                syncAttribute("kindRaw", .stringAttributeType),
                syncAttribute("payloadData", .binaryDataAttributeType),
                syncAttribute("generation", .integer64AttributeType, defaultValue: 1),
                syncAttribute("stateRaw", .stringAttributeType, defaultValue: "pending"),
                syncAttribute("attemptCount", .integer64AttributeType, defaultValue: 0),
                syncAttribute("createdAt", .dateAttributeType),
                syncAttribute("updatedAt", .dateAttributeType),
                syncAttribute("nextAttemptAt", .dateAttributeType, optional: true),
                syncAttribute("inFlightAt", .dateAttributeType, optional: true),
                syncAttribute("lastError", .stringAttributeType, optional: true)
            ]
            syncOperationEntity.uniquenessConstraints = [["coalescingKey"]]
            entities.append(syncOperationEntity)
        }

        if version == .v3 || version == .v4 || version == .v5 || version == .v6 || version == .v7 || version == .v8 {
            func entity(
                _ name: String,
                properties: [NSAttributeDescription],
                unique: [String] = ["id"]
            ) -> NSEntityDescription {
                let entity = NSEntityDescription()
                entity.name = name
                entity.managedObjectClassName = NSStringFromClass(NSManagedObject.self)
                entity.properties = properties
                if !unique.isEmpty { entity.uniquenessConstraints = [unique] }
                return entity
            }

            func attribute(
                _ name: String,
                _ type: NSAttributeType,
                optional: Bool = false,
                defaultValue: Any? = nil
            ) -> NSAttributeDescription {
                let attribute = NSAttributeDescription()
                attribute.name = name
                attribute.attributeType = type
                attribute.isOptional = optional
                attribute.defaultValue = defaultValue
                return attribute
            }

            let scheduleEventEntity = entity("ScheduleEventEntity", properties: [
                attribute("id", .UUIDAttributeType),
                attribute("title", .stringAttributeType),
                attribute("location", .stringAttributeType, defaultValue: ""),
                attribute("notes", .stringAttributeType, defaultValue: ""),
                attribute("colorHex", .stringAttributeType, defaultValue: "#5B8DEF"),
                attribute("startDate", .dateAttributeType),
                attribute("endDate", .dateAttributeType),
                attribute("isAllDay", .booleanAttributeType, defaultValue: false),
                attribute("recurrenceRaw", .stringAttributeType, defaultValue: "none"),
                attribute("weekdaysData", .binaryDataAttributeType, optional: true),
                attribute("recurrenceEndDate", .dateAttributeType, optional: true),
                attribute("alertOffsetMinutes", .integer64AttributeType, optional: true),
                attribute("calendarEventID", .stringAttributeType, optional: true),
                attribute("stableIdentity", .stringAttributeType),
                attribute("createdAt", .dateAttributeType),
                attribute("updatedAt", .dateAttributeType)
            ])

            let scheduleExceptionEntity = entity("ScheduleEventExceptionEntity", properties: [
                attribute("id", .UUIDAttributeType),
                attribute("scheduleEventID", .UUIDAttributeType),
                attribute("originalStartDate", .dateAttributeType),
                attribute("kindRaw", .stringAttributeType),
                attribute("replacementStartDate", .dateAttributeType, optional: true),
                attribute("replacementEndDate", .dateAttributeType, optional: true),
                attribute("replacementTitle", .stringAttributeType, optional: true),
                attribute("createdAt", .dateAttributeType)
            ])

            let longTermPlanEntity = entity("LongTermPlanEntity", properties: [
                attribute("id", .UUIDAttributeType),
                attribute("reminderID", .stringAttributeType),
                attribute("title", .stringAttributeType),
                attribute("stateRaw", .stringAttributeType, defaultValue: "backlog"),
                attribute("horizonKindRaw", .stringAttributeType, defaultValue: "reviewDate"),
                attribute("horizonDate", .dateAttributeType),
                attribute("desiredAnchorsPerWeek", .integer64AttributeType, defaultValue: 2),
                attribute("minimumFocusMinutes", .integer64AttributeType, defaultValue: 25),
                attribute("outcomeModeRaw", .stringAttributeType, defaultValue: "milestone"),
                attribute("lastActiveWeekStart", .dateAttributeType, optional: true),
                attribute("lastValidProgressAt", .dateAttributeType, optional: true),
                attribute("waitingSince", .dateAttributeType),
                attribute("createdAt", .dateAttributeType),
                attribute("updatedAt", .dateAttributeType)
            ], unique: ["reminderID"])

            if version == .v4 || version == .v5 || version == .v6 || version == .v7 || version == .v8 {
                longTermPlanEntity.properties += [
                    attribute("taskTypeListIdentifier", .stringAttributeType, optional: true),
                    attribute("taskTypeListName", .stringAttributeType, optional: true)
                ]
            }

            let longTermWeekEntity = entity("LongTermWeekEntity", properties: [
                attribute("id", .UUIDAttributeType),
                attribute("planID", .UUIDAttributeType),
                attribute("weekStart", .dateAttributeType),
                attribute("isActive", .booleanAttributeType, defaultValue: true),
                attribute("allocatedAnchorCount", .integer64AttributeType, defaultValue: 0),
                attribute("progressBaseline", .doubleAttributeType, defaultValue: 0.0),
                attribute("outcomeModeRaw", .stringAttributeType, defaultValue: "milestone"),
                attribute("isConfirmed", .booleanAttributeType, defaultValue: false),
                attribute("obstacleNote", .stringAttributeType, optional: true),
                attribute("createdAt", .dateAttributeType),
                attribute("updatedAt", .dateAttributeType)
            ])

            let longTermAnchorEntity = entity("LongTermAnchorEntity", properties: [
                attribute("id", .UUIDAttributeType),
                attribute("planID", .UUIDAttributeType),
                attribute("weekCommitmentID", .UUIDAttributeType),
                attribute("reminderID", .stringAttributeType),
                attribute("title", .stringAttributeType),
                attribute("startDate", .dateAttributeType),
                attribute("endDate", .dateAttributeType),
                attribute("stateRaw", .stringAttributeType, defaultValue: "planned"),
                attribute("recoveryOfAnchorID", .UUIDAttributeType, optional: true),
                attribute("calendarEventID", .stringAttributeType, optional: true),
                attribute("stableIdentity", .stringAttributeType),
                attribute("reminderCount", .integer64AttributeType, defaultValue: 0),
                attribute("lastReminderAt", .dateAttributeType, optional: true),
                attribute("activeSeconds", .doubleAttributeType, defaultValue: 0.0),
                attribute("progressBaseline", .doubleAttributeType, defaultValue: 0.0),
                attribute("progressAfter", .doubleAttributeType, optional: true),
                attribute("milestoneEvidence", .stringAttributeType, optional: true),
                attribute("sessionDedupeKeysData", .binaryDataAttributeType, optional: true),
                attribute("createdAt", .dateAttributeType),
                attribute("updatedAt", .dateAttributeType)
            ])

            if version == .v7 || version == .v8 {
                longTermAnchorEntity.properties.append(attribute("isManuallyScheduled", .booleanAttributeType, optional: true))
            }
            if version == .v8 {
                // Optional, so V7 stores migrate lightweight with no value: effort then falls back
                // to the Reminder's own estimate.
                longTermPlanEntity.properties.append(attribute("effortMinutes", .integer64AttributeType, optional: true))
            }
            entities.append(contentsOf: [
                scheduleEventEntity,
                scheduleExceptionEntity,
                longTermPlanEntity,
                longTermWeekEntity,
                longTermAnchorEntity
            ])

            if version == .v4 || version == .v5 || version == .v6 || version == .v7 || version == .v8 {
                let availabilityBlockEntity = entity("AvailabilityBlockEntity", properties: [
                    attribute("id", .UUIDAttributeType),
                    attribute("startDate", .dateAttributeType),
                    attribute("endDate", .dateAttributeType),
                    attribute("taskTypeListIDsData", .binaryDataAttributeType),
                    attribute("recurrenceRaw", .stringAttributeType, defaultValue: "oneDate"),
                    attribute("weekdaysData", .binaryDataAttributeType, optional: true),
                    attribute("recurrenceEndDate", .dateAttributeType, optional: true),
                    attribute("createdAt", .dateAttributeType),
                    attribute("updatedAt", .dateAttributeType)
                ])
                entities.append(availabilityBlockEntity)
            }
        }

        model.entities = entities
        model.versionIdentifiers = [version.rawValue]
        return model
    }

    /// The first released store predates the Reminder-to-Small-To-Do transfer fields and did not
    /// carry a model version identifier. Keep this exact source model available so those stores can
    /// be backed up and lightweight-migrated without redefining the frozen V1 schema.
    static func makeLegacyPreTransferManagedObjectModel() -> NSManagedObjectModel {
        let model = makeManagedObjectModel(version: .v1)
        model.entitiesByName["QuickTodoEntity"]?.properties.removeAll {
            $0.name == "sourceReminderID" || $0.name == "sourceReminderCleanupPending"
        }
        model.versionIdentifiers = []
        return model
    }

    /// Compatibility wrapper for legacy call sites. New transactional paths should use
    /// saveContextThrowing() and decide whether to roll back or surface the failure.
    @discardableResult
    func saveContext() -> Result<Void, Error> {
        do {
            try saveContextThrowing()
            return .success(())
        } catch {
            return .failure(error)
        }
    }

    /// Compatibility boundary for older, non-throwing UI flows. A failed save is rolled back and
    /// surfaced through the shared health model instead of being printed or silently ignored.
    /// New transactional code should continue to call `saveContextThrowing()` directly.
    @discardableResult
    func saveContextReportingFailure() -> Bool {
        switch saveContext() {
        case .success:
            return true
        case .failure(let error):
            container.viewContext.rollback()
            RuntimeStorageFailureReporter.report(error)
            return false
        }
    }

    func saveContextThrowing() throws {
        let context = persistentContainer.viewContext
        if let failure = preparationFailure {
            throw failure
        }
        guard isPrepared else {
            throw PreparationError.storeNotReady
        }
        guard context.hasChanges else { return }
        try context.save()
    }
    
    var viewContext: NSManagedObjectContext {
        persistentContainer.viewContext
    }

    private func startPreparationIfNeeded() {
        var shouldStart = false
        preparationLock.lock()
        if case .idle = preparationState {
            preparationState = .loading([])
            shouldStart = true
        }
        preparationLock.unlock()

        if shouldStart {
            loadPersistentStore()
        }
    }

    private func loadPersistentStore() {
        container.loadPersistentStores { [self] _, error in
            finishPreparation(with: error)
        }
    }

    private func finishPreparation(with error: Error?) {
        let continuations: [CheckedContinuation<Void, Error>]
        preparationLock.lock()
        switch preparationState {
        case .loading(let pending):
            continuations = pending
            if let error {
                preparationState = .failed(error)
            } else {
                preparationState = .ready
            }
        case .idle, .ready, .failed:
            continuations = []
        }
        preparationLock.unlock()

        for continuation in continuations {
            if let error {
                continuation.resume(throwing: error)
            } else {
                continuation.resume()
            }
        }
    }
}
