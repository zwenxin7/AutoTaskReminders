import CloudKit
import Combine
import Foundation

@MainActor
final class PhoneMacPlanSync: ObservableObject {
    static let shared = PhoneMacPlanSync()

    private struct State: Codable, Equatable {
        var replica = PhonePlanReplica()
        var observed: [String: SharedPhonePlan] = [:]
        var account: String?
        var enabled = false
    }

    @Published private var state = State()
    @Published private(set) var status: String?
    private let stateKey = "iphonePlanSync.v1"
    private let cloud = PhonePlanCloud.entitledContainer.map(PhonePlanCloud.init)
    private var polling: AnyCancellable?
    private var observer: AnyCancellable?
    private var work: Task<Void, Never>?
    private var requested = false
    private let storageIsUsable: Bool

    private init() {
        if let bytes = UserDefaults.standard.data(forKey: stateKey) {
            let stored = try? JSONDecoder().decode(State.self, from: bytes)
            storageIsUsable = stored != nil
            if let stored { state = stored }
            else { status = "The iPhone sync state could not be read. Existing plans were kept." }
        } else {
            storageIsUsable = true
        }
    }

    var available: Bool { cloud != nil }
    var enabled: Bool { state.enabled }
    var conflicts: [PhonePlanReplica.Conflict] { state.replica.conflicts.values.sorted { $0.id < $1.id } }

    func start() {
        guard available, polling == nil else { return }
        polling = Timer.publish(every: 30, on: .main, in: .common).autoconnect().sink { [weak self] _ in self?.requestSync() }
        observer = DailyPlanManager.shared.$calendarRevision.dropFirst().sink { [weak self] _ in
            Task { @MainActor in self?.requestSync() }
        }
        requestSync()
    }

    func setEnabled(_ enabled: Bool) {
        do { try save { $0.enabled = enabled } }
        catch { status = error.localizedDescription }
        if state.enabled { requestSync() } else { status = nil }
    }

    func resolve(_ conflict: PhonePlanReplica.Conflict, keepLocal: Bool) {
        guard DailyPlanManager.shared.scheduledBlock(id: conflict.id)?.state != .started else {
            status = "Finish the active session before resolving its plan."
            return
        }
        do {
            try save { $0.replica.resolve(conflict.id, keepLocal: keepLocal) }
            try project()
            requestSync()
        } catch { status = error.localizedDescription }
    }

    func requestSync() {
        guard enabled, storageIsUsable, let cloud else { return }
        requested = true
        guard work == nil else { return }
        work = Task {
            defer { work = nil }
            var retriedConflict = false
            while requested && enabled {
                requested = false
                do {
                    let incoming = try await cloud.download(account: state.account)
                    guard enabled else { return }
                    try capture()
                    var proposal: [String: PhonePlanReplica.Entry] = [:]
                    try save {
                        $0.account = incoming.account
                        proposal = $0.replica.merge(incoming.entries)
                    }
                    try project()
                    if proposal != incoming.entries {
                        try await cloud.upload(proposal, basedOn: incoming)
                        try save { $0.replica.acknowledge(proposal) }
                    }
                } catch {
                    status = error.localizedDescription
                    if let error = error as? CKError, error.code == .serverRecordChanged, !retriedConflict {
                        retriedConflict = true
                        requested = true
                        continue
                    }
                    break
                }
            }
        }
    }

    private func save(_ operation: (inout State) -> Void) throws {
        guard storageIsUsable else { throw PhonePlanCloud.Failure.invalidDocument }
        var next = state
        operation(&next)
        guard next != state else { return }
        let bytes = try JSONEncoder().encode(next)
        UserDefaults.standard.set(bytes, forKey: stateKey)
        state = next
    }

    /// Compare only plans this Mac actually saw. A missing EventKit task, or pruning old
    /// Mac history, is not a user deletion of a cloud plan.
    private func capture() throws {
        let raw = DailyPlanManager.shared.plannedCalendarBlocks
        let ids = Set(raw.map(\.id))
        let refs = ReminderSyncEngine.shared.phoneTaskReferences
        let recent = Date().addingTimeInterval(-7 * 86400)
        try save { next in
            for (id, prior) in next.observed where !ids.contains(id) && prior.time.end > recent {
                next.replica.edit(id, .deleted)
                next.observed[id] = nil
            }
            for block in raw {
                // Keep the iPhone app's document readable. Remove this when that app accepts any length.
                guard PhonePlanTime.olderAppMinutes.contains(block.durationMinutes) else {
                    if next.observed[block.id] != nil { next.replica.edit(block.id, .deleted); next.observed[block.id] = nil }
                    continue
                }
                guard block.endDate > recent, let ref = refs[block.taskID] ?? next.observed[block.id]?.task else { continue }
                let value = shared(block, ref: ref)
                if next.observed[block.id] != value {
                    if let prior = next.observed[block.id], prior.time == value.time, !prior.finished, value.finished,
                       next.replica.entries[block.id] != .plan(prior) {
                        // Finishing a local timer must not undo a remote move or deletion that
                        // arrived while the original block was protected by the active session.
                        continue
                    }
                    next.replica.edit(block.id, .plan(value))
                    next.observed[block.id] = value
                }
            }
        }
    }

    private func project() throws {
        let manager = DailyPlanManager.shared
        let entries = state.replica.entries
        let local = Dictionary(manager.plannedCalendarBlocks.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let refs = ReminderSyncEngine.shared.phoneTaskReferences.map { ($0.key, $0.value) }
        let tasks = ReminderSyncEngine.shared.allTasks
        var observed = state.observed
        var changes: [DailyPlanBlock] = []
        var deletes = Set<String>()
        var waiting = false
        for (id, entry) in entries {
            let current = local[id]
            guard current?.state != .started else { continue }
            switch entry {
            case .deleted:
                if observed[id] != nil { deletes.insert(id); observed[id] = nil }
            case let .plan(plan):
                guard current != nil || plan.time.end > Date().addingTimeInterval(-7 * 86400) else { continue }
                guard plan.time.isValid(calendar: .autoupdatingCurrent) else { waiting = true; continue }
                if let current, observed[id] == plan, shared(current, ref: plan.task) == plan { continue }
                let match = plan.task.match(among: refs)
                if let current, observed[id]?.task != plan.task, match != current.taskID {
                    waiting = true
                    continue
                }
                let task = tasks.first { $0.id == match || ($0.id == current?.taskID && observed[id]?.task == plan.task) }
                if current == nil && task == nil { waiting = true; continue }
                var block: DailyPlanBlock
                if let current { block = current }
                else if let task { block = DailyPlanBlock(task: task, startDate: plan.time.start, durationMinutes: plan.time.minutes) }
                else { continue }
                block.id = id
                let changedTime = block.startDate != plan.time.start || block.durationMinutes != plan.time.minutes
                if changedTime {
                    block.startDate = plan.time.start
                    block.durationMinutes = plan.time.minutes
                    block.lastNotifiedAt = nil
                    block.snoozedUntil = nil
                }
                if plan.finished { block.state = .completed }
                else if changedTime || current == nil || block.state == .completed {
                    block.state = plan.time.end > Date() ? .pending : .needsReplan
                }
                if block != current { changes.append(block) }
                observed[id] = plan
            }
        }
        guard manager.applyPhonePlanChanges(replacements: changes, deletions: deletes) else { throw PhonePlanCloud.Failure.invalidDocument }
        try save { $0.observed = observed }
        status = !conflicts.isEmpty ? "Some plans need a sync decision." :
            waiting ? "Waiting for matching Apple Reminders or a compatible calendar day." : nil
    }

    private func shared(_ block: DailyPlanBlock, ref: PhoneTaskReference) -> SharedPhonePlan {
        SharedPhonePlan(id: block.id, task: ref, time: PhonePlanTime(start: block.startDate, minutes: block.durationMinutes),
                        finished: block.state == .completed)
    }

    func describe(_ entry: PhonePlanReplica.Entry) -> String {
        switch entry {
        case .deleted: return "Removed"
        case let .plan(plan): return plan.time.start.formatted(date: .abbreviated, time: .shortened) + " · \(plan.time.minutes) min"
        }
    }
}
