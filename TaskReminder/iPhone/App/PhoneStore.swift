#if os(iOS)
import EventKit
import CloudKit
import Foundation
import SwiftUI
import UserNotifications

enum PhonePermission: CaseIterable {
    case reminders, calendar, notifications, alarms
}

enum PhonePermissionState: Equatable {
    case checking, request, settings, enableInApp, enabled, restricted, unsupported
}

struct PhoneTaskDraft: Equatable {
    var title = ""
    var notes = ""
    var listID = ""
    var due: DateComponents?
    var minutes = 30
    var priority = 0
    var steps: [PhoneStep] = []
}

struct PhoneStep: Codable, Identifiable, Equatable {
    var id = UUID()
    var title = ""
    var minutes = 15
    var done = false
    var reminderID: String?
    var reference: PhoneTaskReference?
    var originalTitle: String?
    var originalDone: Bool?
    var writtenSummary: String?
}

struct PhoneTaskDetails: Codable, Equatable {
    var minutes = 30
    var priority = 0
    var progress = 0.0
    var steps: [PhoneStep] = []
    var estimate: Int { steps.isEmpty ? minutes : steps.reduce(0) { $0 + $1.minutes } }
}

struct PhoneCalendarItem: Identifiable {
    let id: String
    let title: String
    let range: DateInterval
    let allDay: Bool
}

struct PhoneRoute: Identifiable {
    let id: String
}

private struct PhoneStorage: Codable {
    var plans: [String: LocalPhonePlan] = [:]
    var details: [String: PhoneTaskDetails] = [:]
    var session: PhoneFocusSession?
    var draftProgress = 0.0
    var replica = PhonePlanReplica()
    var cloudEnabled = false
    var cloudAccount: String?
}

@MainActor
final class PhoneStore: ObservableObject {
    enum Failure: LocalizedError {
        case invalidTitle, unavailableTask, staleTask, unfinishedSteps, noList, invalidTime, stalePlan, busy, expired, storage
        var errorDescription: String? {
            switch self {
            case .invalidTitle: return "Enter a name for the task and each step."
            case .unavailableTask: return "This reminder has not appeared on this device or is no longer available."
            case .staleTask: return "This reminder changed since you opened it. Reopen it to edit the latest version."
            case .unfinishedSteps: return "Finish or detach the remaining steps before completing the task."
            case .noList: return "Choose a writable Reminders list."
            case .invalidTime: return "Choose a future start and a duration from 15 to 240 minutes within the same day."
            case .stalePlan: return "This plan changed. Open the updated block to try again."
            case .busy: return "Finish the current session before editing this block or starting another session."
            case .expired: return "This plan is no longer active. Move it to a future time to set another reminder."
            case .storage: return "The local TaskReminder data could not be saved. Your previous data was kept."
            }
        }
    }

    @Published private var data = PhoneStorage()
    @Published private(set) var tasks: [PhoneTask] = []
    @Published private(set) var lists: [(id: String, title: String)] = []
    @Published private(set) var remindersAccess = false
    @Published private(set) var calendarAccess = false
    @Published private(set) var permissions: [PhonePermission: PhonePermissionState] = [:]
    @Published private(set) var cloudStatus: String?
    @Published private(set) var notificationStatus: String?
    @Published var errorMessage: String?
    @Published var route: PhoneRoute?
    @Published var showFocus = false

    private let events = EKEventStore()
    private let file: URL
    private var canWrite = true
    private var refreshNumber = 0
    private var permissionCheck = 0
    private var hasReminderSnapshot = false
    private var cloudRunning = false
    private var cloudRequested = false
    private var notificationWork: Task<Void, Never>?
    private var notificationsDirty = false
    private let cloud = PhonePlanCloud.entitledContainer.map(PhonePlanCloud.init)
    private let activities = PhoneLiveActivities()
    private(set) var undoChange: (before: LocalPhonePlan?, after: LocalPhonePlan?)?

    var plans: [LocalPhonePlan] { Array(data.plans.values) }
    var rootTasks: [PhoneTask] {
        let steps = data.details.values.flatMap(\.steps)
        guard !steps.isEmpty else { return tasks }
        let ids = Set(tasks.map(\.id))
        let references = tasks.compactMap { task in task.reference.map { (task.id, $0) } }
        let childIDs = Set(steps.compactMap { step -> String? in
            if let id = step.reminderID, ids.contains(id) { return id }
            return step.reference?.match(among: references)
        })
        return tasks.filter { !childIDs.contains($0.id) }
    }
    var session: PhoneFocusSession? { data.session }
    var progressDraft: Double { data.draftProgress }
    var cloudEnabled: Bool { data.cloudEnabled }
    var cloudPending: Bool { data.cloudEnabled && data.replica.pending && data.replica.conflicts.isEmpty }
    @Published private(set) var prominentAlarms = UserDefaults.standard.bool(forKey: "plannedSystemAlarms")
    var cloudAvailable: Bool { cloud != nil }
    var conflicts: [PhonePlanReplica.Conflict] { data.replica.conflicts.values.sorted { $0.id < $1.id } }

    init() {
        file = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("TaskReminderPhone/Planner.json")
        do {
            data = try JSONDecoder().decode(PhoneStorage.self, from: Data(contentsOf: file))
        } catch let error as NSError where error.domain == NSCocoaErrorDomain && error.code == NSFileReadNoSuchFileError {
            // A clean install has no planner yet.
        } catch {
            canWrite = false
            errorMessage = "The local planner could not be read. Reopen the app when your device is unlocked. Existing data has been kept."
        }
    }

    func perform(_ work: () throws -> Void) {
        do { try work() } catch { errorMessage = error.localizedDescription }
    }

    private func commit(_ change: (inout PhoneStorage) throws -> Void) throws {
        guard canWrite else { throw Failure.storage }
        var next = data
        try change(&next)
        guard let bytes = try? JSONEncoder().encode(next) else { throw Failure.storage }
        do {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try bytes.write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        } catch { throw Failure.storage }
        data = next
    }

    var needsPermissionSetup: Bool {
        permissions[.notifications] != nil && permissions.values.contains {
            $0 == .request || $0 == .settings || $0 == .enableInApp
        }
    }

    func permissionState(_ permission: PhonePermission) -> PhonePermissionState {
        permissions[permission] ?? .checking
    }

    private func eventPermission(_ entity: EKEntityType) -> PhonePermissionState {
        switch EKEventStore.authorizationStatus(for: entity) {
        case .fullAccess: return .enabled
        case .notDetermined, .writeOnly: return .request
        case .restricted: return .restricted
        case .denied: return .settings
        @unknown default: return .settings
        }
    }

    func refreshPermissionSettings() async {
        permissionCheck += 1
        let check = permissionCheck
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        guard check == permissionCheck else { return }
        var next: [PhonePermission: PhonePermissionState] = [
            .reminders: eventPermission(.reminder),
            .calendar: eventPermission(.event)
        ]
        switch settings.authorizationStatus {
        case .authorized, .ephemeral: next[.notifications] = .enabled
        case .notDetermined: next[.notifications] = .request
        case .denied, .provisional: next[.notifications] = .settings
        @unknown default: next[.notifications] = .settings
        }
        next[.alarms] = alarmPermission()
        if next != permissions { permissions = next }
        calendarAccess = next[.calendar] == .enabled
    }

    private func alarmPermission() -> PhonePermissionState {
        guard #available(iOS 26, *) else { return .unsupported }
        switch PhoneAlarms.permission {
        case .authorized: return prominentAlarms ? .enabled : .enableInApp
        case .notDetermined: return .request
        case .denied: return .settings
        @unknown default: return .settings
        }
    }

    func requestPermission(_ permission: PhonePermission) async throws {
        let state = permissionState(permission)
        guard state == .request || state == .enableInApp else { return }
        switch permission {
        case .reminders:
            _ = try await events.requestFullAccessToReminders()
            await refreshReminders()
        case .calendar:
            _ = try await events.requestFullAccessToEvents()
        case .notifications:
            _ = try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
            updateNotifications()
        case .alarms:
            if #available(iOS 26, *) {
                if state == .enableInApp {
                    setProminentAlarms(true)
                } else if try await PhoneAlarms.authorize() {
                    setProminentAlarms(true)
                }
            }
        }
        await refreshPermissionSettings()
    }

    /// Record the explicit choice to use prominent alarms. AlarmKit itself still
    /// requires authorization before the scheduler will deliver any alarms.
    func setProminentAlarms(_ enabled: Bool) {
        prominentAlarms = enabled
        UserDefaults.standard.set(enabled, forKey: "plannedSystemAlarms")
        permissions[.alarms] = alarmPermission()
        updateNotifications()
    }

    func refreshReminders() async {
        refreshNumber += 1
        let request = refreshNumber
        remindersAccess = EKEventStore.authorizationStatus(for: .reminder) == .fullAccess
        calendarAccess = EKEventStore.authorizationStatus(for: .event) == .fullAccess
        guard remindersAccess else {
            tasks = []; lists = []
            hasReminderSnapshot = true
            updateNotifications()
            return
        }
        lists = events.calendars(for: .reminder).filter(\.allowsContentModifications).map { ($0.calendarIdentifier, $0.title) }
        let predicate = events.predicateForReminders(in: nil)
        let values: [PhoneTask]? = await withCheckedContinuation { continuation in
            events.fetchReminders(matching: predicate) { reminders in
                // Only copy values out of the EventKit callback.
                continuation.resume(returning: reminders?.map(Self.snapshot))
            }
        }
        guard request == refreshNumber else { return }
        if let values {
            hasReminderSnapshot = true
            tasks = values.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
            promoteNewPlanReferences(values)
        } else if errorMessage == nil {
            errorMessage = "Apple Reminders could not be refreshed. Existing tasks and plans were kept."
        }
        updateNotifications()
    }

    private func promoteNewPlanReferences(_ tasks: [PhoneTask]) {
        let references = Dictionary(tasks.compactMap { task in task.reference.map { (task.id, $0) } },
                                    uniquingKeysWith: { first, _ in first })
        let eligible = plans.compactMap { plan -> LocalPhonePlan? in
            guard plan.reference == nil, let local = plan.localTaskID, let reference = references[local] else { return nil }
            return LocalPhonePlan(id: plan.id, localTaskID: local, reference: reference, time: plan.time,
                                  finished: plan.finished, snoozedUntil: plan.snoozedUntil)
        }
        guard !eligible.isEmpty else { return }
        do {
            try commit { state in
                for plan in eligible {
                    state.plans[plan.id] = plan
                    if let shared = plan.sharing { state.replica.edit(plan.id, .plan(shared)) }
                }
            }
            requestCloudSync()
        } catch { errorMessage = error.localizedDescription }
    }

    private nonisolated static func snapshot(_ reminder: EKReminder) -> PhoneTask {
        let calendar = reminder.calendar
        // Exchange reminder external IDs are device-specific. Local and subscribed accounts
        // likewise do not provide a reliable writable cross-device identity.
        let reference: PhoneTaskReference? = if calendar?.source.sourceType == .calDAV, !reminder.calendarItemExternalIdentifier.isEmpty {
            PhoneTaskReference(externalID: reminder.calendarItemExternalIdentifier, listName: calendar?.title ?? "")
        } else { nil }
        return PhoneTask(id: reminder.calendarItemIdentifier, reference: reference, title: reminder.title ?? "",
                         notes: reminder.notes ?? "", due: reminder.dueDateComponents,
                         listID: calendar?.calendarIdentifier ?? "", listName: calendar?.title ?? "", done: reminder.isCompleted,
                         listColor: listColor(calendar?.cgColor))
    }

    private nonisolated static func listColor(_ color: CGColor?) -> UInt32? {
        guard let color, let space = CGColorSpace(name: CGColorSpace.sRGB),
              let rgb = color.converted(to: space, intent: .defaultIntent, options: nil)?.components,
              rgb.count >= 3 else { return nil }
        func channel(_ value: CGFloat) -> UInt32 { UInt32((min(1, max(0, value)) * 255).rounded()) }
        return channel(rgb[0]) << 16 | channel(rgb[1]) << 8 | channel(rgb[2])
    }

    func calendarItems(in range: DateInterval) -> [PhoneCalendarItem] {
        guard calendarAccess else { return [] }
        return events.events(matching: events.predicateForEvents(withStart: range.start, end: range.end, calendars: nil))
            .compactMap { event in
                guard let start = event.startDate, let end = event.endDate, end > start else { return nil }
                let id = (event.eventIdentifier ?? event.calendarItemIdentifier) + ":" + String(start.timeIntervalSinceReferenceDate)
                return PhoneCalendarItem(id: id, title: event.title ?? "Calendar event",
                                         range: DateInterval(start: start, end: end), allDay: event.isAllDay)
            }
    }

    func details(for task: PhoneTask) -> PhoneTaskDetails {
        var result = data.details[task.id] ?? PhoneTaskDetails()
        result.steps = result.steps.map { step in
            guard let child = currentStep(step) else { return step }
            var value = step
            value.reminderID = child.id
            value.title = child.title
            value.done = child.done
            value.originalTitle = child.title
            value.originalDone = child.done
            return value
        }
        return result
    }

    private func currentStep(_ step: PhoneStep) -> PhoneTask? {
        if let id = step.reminderID, let item = tasks.first(where: { $0.id == id }) { return item }
        return step.reference?.match(among: tasks.compactMap { child in child.reference.map { (child, $0) } })
    }

    private func withoutRelationshipLine(_ line: String?, in notes: String?) -> String? {
        guard let line, let notes else { return notes }
        if notes == line { return nil }
        let suffix = "\n\n" + line
        if notes.hasSuffix(suffix) { return String(notes.dropLast(suffix.count)) }
        return notes
    }

    func draft(for task: PhoneTask?) -> PhoneTaskDraft {
        if let task {
            let meta = details(for: task)
            return PhoneTaskDraft(title: task.title, notes: task.notes, listID: task.listID, due: task.due,
                                  minutes: meta.minutes, priority: meta.priority, steps: meta.steps)
        }
        return PhoneTaskDraft(listID: events.defaultCalendarForNewReminders()?.calendarIdentifier ?? lists.first?.id ?? "")
    }

    func task(for plan: LocalPhonePlan) -> PhoneTask? {
        if let id = plan.localTaskID, let local = tasks.first(where: { $0.id == id }) { return local }
        if let reference = plan.reference {
            return reference.match(among: tasks.compactMap { task in task.reference.map { (task, $0) } })
        }
        return nil
    }

    func saveTask(_ draft: PhoneTaskDraft, original: PhoneTask?) async throws {
        guard canWrite else { throw Failure.storage }
        let title = draft.title.trimmingCharacters(in: .whitespacesAndNewlines)
        var steps = draft.steps.map { step in
            var value = step
            value.title = step.title.trimmingCharacters(in: .whitespacesAndNewlines)
            return value
        }
        guard !title.isEmpty, steps.allSatisfy({ !$0.title.isEmpty }) else { throw Failure.invalidTitle }
        guard remindersAccess, let list = events.calendar(withIdentifier: draft.listID), list.allowsContentModifications else { throw Failure.noList }
        let reminder: EKReminder
        if let original {
            guard let existing = events.calendarItem(withIdentifier: original.id) as? EKReminder else { throw Failure.unavailableTask }
            var snapshot = Self.snapshot(existing)
            snapshot.listColor = original.listColor
            guard snapshot == original else { throw Failure.staleTask }
            reminder = existing
        } else {
            reminder = EKReminder(eventStore: events)
        }
        reminder.title = title
        reminder.notes = draft.notes.isEmpty ? nil : draft.notes
        if reminder.calendar?.calendarIdentifier != list.calendarIdentifier { reminder.calendar = list }
        reminder.dueDateComponents = draft.due
        var details = original.map { self.details(for: $0) } ?? PhoneTaskDetails()
        let oldSteps = details.steps
        let summary = "所属任务：" + title.components(separatedBy: .newlines).joined(separator: " ")
        var children: [EKReminder] = []
        do {
            for step in steps {
                let child: EKReminder
                if let id = step.reminderID {
                    guard id != original?.id, let existing = events.calendarItem(withIdentifier: id) as? EKReminder else {
                        throw Failure.unavailableTask
                    }
                    let snapshot = Self.snapshot(existing)
                    guard step.originalTitle == snapshot.title, step.originalDone == snapshot.done else { throw Failure.staleTask }
                    child = existing
                } else {
                    child = EKReminder(eventStore: events)
                    child.calendar = list
                }
                child.title = step.title
                child.isCompleted = step.done
                let notes = withoutRelationshipLine(step.writtenSummary, in: child.notes)
                if notes == child.notes && step.writtenSummary != nil && child.notes?.contains(summary) == true {
                    // The same app-owned line was moved in the note. Leave user text untouched.
                } else if step.writtenSummary == nil || notes != child.notes || child.notes?.contains(step.writtenSummary ?? "") == false {
                    child.notes = notes.flatMap { $0.isEmpty ? nil : $0 + "\n\n" }.map { $0 + summary } ?? summary
                }
                children.append(child)
                try events.save(child, commit: false)
            }
            let retained = Set(steps.map(\.id))
            for step in oldSteps where !retained.contains(step.id) {
                guard let id = step.reminderID, let child = events.calendarItem(withIdentifier: id) as? EKReminder else { continue }
                let cleaned = withoutRelationshipLine(step.writtenSummary, in: child.notes)
                if cleaned != child.notes { child.notes = cleaned; try events.save(child, commit: false) }
            }
            try events.save(reminder, commit: false)
            try events.commit()
        } catch {
            events.reset()
            throw error
        }
        for i in steps.indices {
            let child = Self.snapshot(children[i])
            steps[i].reminderID = child.id
            steps[i].reference = child.reference
            steps[i].originalTitle = child.title
            steps[i].originalDone = child.done
            if child.notes == summary || child.notes.hasSuffix("\n\n" + summary) { steps[i].writtenSummary = summary }
        }
        let id = reminder.calendarItemIdentifier
        details.minutes = draft.minutes; details.priority = draft.priority; details.steps = steps
        do {
            try commit { state in
                state.details[id] = details
                let next = Self.snapshot(reminder)
                if let original, id != original.id || next.reference != original.reference {
                    // EventKit may assign a different local ID after a move between lists/accounts.
                    if id != original.id { state.details[original.id] = nil }
                    for (key, previous) in state.plans where previous.localTaskID == original.id {
                        let replacement = LocalPhonePlan(id: key, localTaskID: id, reference: next.reference,
                            time: previous.time, finished: previous.finished, snoozedUntil: previous.snoozedUntil)
                        state.plans[key] = replacement
                        if let shared = replacement.sharing { state.replica.edit(key, .plan(shared)) }
                        else if previous.reference != nil { state.replica.edit(key, .deleted) }
                    }
                }
            }
        } catch {
            // The native reminder has already been saved. Do not leave the new-task
            // form open for a retry that would create a duplicate reminder.
            errorMessage = "The reminder was saved to Apple Reminders. TaskReminder-specific details could not be saved."
        }
        await refreshReminders()
        requestCloudSync()
    }

    func completeTask(_ task: PhoneTask, done: Bool) async throws {
        if done, details(for: task).steps.contains(where: { !$0.done }) { throw Failure.unfinishedSteps }
        guard let item = events.calendarItem(withIdentifier: task.id) as? EKReminder else { throw Failure.unavailableTask }
        guard Self.snapshot(item).done == task.done else { throw Failure.staleTask }
        item.isCompleted = done
        try events.save(item, commit: true)
        if done, session?.taskID == task.id { try discardFocus() }
        await refreshReminders()
    }

    func add(_ task: PhoneTask, at time: PhonePlanTime) throws {
        guard tasks.contains(where: { $0.id == task.id && !$0.done }) else { throw Failure.unavailableTask }
        try replace(nil, with: LocalPhonePlan(id: UUID().uuidString, localTaskID: task.id,
                    reference: task.reference, time: time))
    }

    func move(_ original: LocalPhonePlan, to time: PhonePlanTime) throws {
        var replacement = original
        replacement.time = time
        replacement.snoozedUntil = nil
        try replace(original, with: replacement)
    }

    func delete(_ plan: LocalPhonePlan) throws { try replace(plan, with: nil) }

    func undo() throws {
        guard let change = undoChange else { return }
        try replace(change.after, with: change.before, isUndo: true)
        undoChange = nil
    }

    private func replace(_ before: LocalPhonePlan?, with proposed: LocalPhonePlan?, isUndo: Bool = false) throws {
        guard let id = before?.id ?? proposed?.id else { return }
        let current = data.plans[id]
        let after: LocalPhonePlan?
        if let before {
            guard let current, current.matchesSchedule(of: before) else { throw Failure.stalePlan }
            // Keep any new EventKit binding added since this edit or drag began.
            after = proposed.map { current.applyingSchedule(from: $0) }
        } else {
            guard current == nil else { throw Failure.stalePlan }
            after = proposed
        }
        guard session?.blockID != id, current?.finished != true else { throw Failure.busy }
        if let after {
            let now = Date()
            let unchangedStart = current?.time.start == after.time.start
            let validTime = unchangedStart ? after.time.end > now : after.time.start >= now
            guard after.time.isValid(calendar: .autoupdatingCurrent), validTime || isUndo else { throw Failure.invalidTime }
        }
        try commit { state in
            state.plans[id] = after
            if let shared = after?.sharing { state.replica.edit(id, .plan(shared)) }
            else if current?.reference != nil { state.replica.edit(id, .deleted) }
        }
        if !isUndo { undoChange = (current, after) }
        updateNotifications()
        requestCloudSync()
    }

    func openPlan(_ id: String, delivery: Date? = nil) {
        guard let block = data.plans[id], !block.finished, task(for: block)?.done == false else { return }
        if let delivery, abs((block.snoozedUntil ?? block.time.start).timeIntervalSince(delivery)) > 1 { return }
        guard block.time.end > Date() else { errorMessage = Failure.expired.localizedDescription; return }
        if session != nil {
            if delivery == nil { showFocus = true }
            return
        }
        route = PhoneRoute(id: id)
    }

    func start(_ id: String) throws {
        guard session == nil else { throw Failure.busy }
        guard let block = data.plans[id], let task = task(for: block), !task.done, !block.finished else { throw Failure.unavailableTask }
        let now = Date()
        guard block.time.end > now else { throw Failure.expired }
        let focus = PhoneFocusSession(blockID: id, taskID: task.id, title: task.title, minutes: block.time.minutes, now: now)
        try commit { state in
            state.session = focus
            state.draftProgress = details(for: task).progress
        }
        route = nil
        showFocus = true
        updateSessionSurfaces()
    }

    func updateProgressDraft(_ value: Double) throws {
        try commit { $0.draftProgress = min(1, max(0, value)) }
    }

    func togglePause() throws {
        guard var current = session else { return }
        current.togglePause(now: Date())
        try commit { $0.session = current }
        updateSessionSurfaces()
    }

    func finish(progress: Double) throws {
        guard let focus = session else { return }
        try commit { state in
            var details = state.details[focus.taskID] ?? PhoneTaskDetails()
            details.progress = min(1, max(0, progress))
            state.details[focus.taskID] = details
            if var plan = state.plans[focus.blockID],
               plan.sharing.map({ state.replica.entries[plan.id] == .plan($0) }) ?? true {
                plan.finished = true
                plan.snoozedUntil = nil
                state.plans[plan.id] = plan
                if let shared = plan.sharing { state.replica.edit(plan.id, .plan(shared)) }
            }
            state.session = nil
        }
        showFocus = false
        updateSessionSurfaces()
        applyCloudEntries()
        requestCloudSync()
    }

    func discardFocus() throws {
        try commit { $0.session = nil }
        showFocus = false
        updateSessionSurfaces()
        applyCloudEntries()
    }

    func snooze(_ id: String) throws {
        guard var block = data.plans[id], !block.finished, session?.blockID != id else { throw Failure.stalePlan }
        let until = Date().addingTimeInterval(600)
        guard until < block.time.end else { throw Failure.expired }
        block.snoozedUntil = until
        try commit { $0.plans[id] = block }
        route = nil
        updateNotifications()
    }

    func becomeActive() async {
        await refreshReminders()
        await refreshPermissionSettings()
        updateSessionSurfaces()
        requestCloudSync()
    }

    func updateSessionSurfaces() {
        activities.reconcile(with: session)
        updateNotifications()
    }

    func openActivityURL(_ url: URL) {
        guard url.scheme == "taskreminderphone", url.host == "focus",
              UUID(uuidString: url.lastPathComponent) == session?.id, session != nil else { return }
        showFocus = true
    }

    func setCloudEnabled(_ enabled: Bool) {
        perform { try commit { $0.cloudEnabled = enabled } }
        if cloudEnabled { requestCloudSync() } else { cloudStatus = nil }
    }

    func resolve(_ id: String, keepLocal: Bool) {
        perform {
            try commit { $0.replica.resolve(id, keepLocal: keepLocal) }
            applyCloudEntries()
            requestCloudSync()
        }
    }

    func requestCloudSync() {
        guard data.cloudEnabled else { return }
        guard let cloud else { cloudStatus = PhonePlanCloud.Failure.unavailable.localizedDescription; return }
        cloudRequested = true
        guard !cloudRunning else { return }
        cloudRunning = true
        Task {
            defer { cloudRunning = false }
            var retriedConflict = false
            while cloudRequested && data.cloudEnabled {
                cloudRequested = false
                do {
                    let incoming = try await cloud.download(account: data.cloudAccount)
                    guard data.cloudEnabled else { return }
                    var proposal: [String: PhonePlanReplica.Entry] = [:]
                    try commit {
                        $0.cloudAccount = incoming.account
                        proposal = $0.replica.merge(incoming.entries)
                    }
                    applyCloudEntries()
                    if proposal != incoming.entries {
                        try await cloud.upload(proposal, basedOn: incoming)
                        try commit { $0.replica.acknowledge(proposal) }
                    }
                    cloudStatus = data.replica.conflicts.isEmpty ? nil : "Some plans need a sync decision."
                } catch {
                    cloudStatus = error.localizedDescription
                    // One immediate refresh after a concurrent write; other errors wait
                    // for the next foreground refresh or explicit retry.
                    if let ck = error as? CKError, ck.code == .serverRecordChanged, !retriedConflict {
                        retriedConflict = true
                        cloudRequested = true
                        continue
                    }
                    break
                }
            }
        }
    }

    private func applyCloudEntries() {
        var updated = data.plans
        for (id, entry) in data.replica.entries {
            guard session?.blockID != id else { continue }
            switch entry {
            case .deleted:
                updated[id] = nil
            case let .plan(shared):
                let prior = updated[id]
                let sameTask = prior?.reference == shared.task
                let unchangedTime = prior?.time == shared.time
                updated[id] = LocalPhonePlan(id: id, localTaskID: sameTask ? prior?.localTaskID : nil,
                    reference: shared.task, time: shared.time, finished: shared.finished,
                    snoozedUntil: sameTask && unchangedTime && !shared.finished ? prior?.snoozedUntil : nil)
            }
        }
        if updated != data.plans {
            perform { try commit { $0.plans = updated } }
            if let route, data.plans[route.id] == nil { self.route = nil }
            updateNotifications()
        }
    }

    private func updateNotifications() {
        // A failed initial EventKit fetch is not evidence that previously scheduled tasks were removed.
        guard hasReminderSnapshot else { return }
        notificationsDirty = true
        guard notificationWork == nil else { return }
        notificationWork = Task {
            defer { notificationWork = nil }
            while notificationsDirty {
                notificationsDirty = false
                do {
                    let upcoming: [(LocalPhonePlan, String)] = plans.compactMap { block in
                        guard !block.finished, session?.blockID != block.id,
                              let task = task(for: block), !task.done else { return nil }
                        return (block, task.title)
                    }
                    var alarms: (handled: Set<String>, issue: String?) = ([], nil)
                    if #available(iOS 26, *) {
                        alarms = await PhoneAlarms.reconcile(upcoming, enabled: prominentAlarms)
                    }
                    let notificationIssue = try await PhoneNotificationPlan.replace(
                        plans: upcoming.filter { !alarms.handled.contains($0.0.id) }, session: session)
                    notificationStatus = [alarms.issue, notificationIssue].compactMap { $0 }.joined(separator: "\n")
                    if notificationStatus?.isEmpty == true { notificationStatus = nil }
                } catch { notificationStatus = error.localizedDescription }
            }
        }
    }
}
#endif
