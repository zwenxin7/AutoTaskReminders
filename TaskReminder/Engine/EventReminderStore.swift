import Foundation

/// Events made by dragging in the sidebar Calendar pop up when they start.
/// Other events never do, so this keeps its own short list instead of changing saved events.
@MainActor
final class EventReminderStore {
    static let shared = EventReminderStore()
    static let delay: TimeInterval = 5 * 60

    struct Record: Codable, Equatable {
        /// The start that was already shown. A moved event shows again at its new start.
        var shownStart: Date?
        var delayedUntil: Date?
    }

    private static let key = "eventReminders.v1"
    private let defaults: UserDefaults
    private(set) var records: [UUID: Record]

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let saved = defaults.data(forKey: Self.key).flatMap { try? JSONDecoder().decode([String: Record].self, from: $0) } ?? [:]
        records = Dictionary(uniqueKeysWithValues: saved.compactMap { key, value in UUID(uuidString: key).map { ($0, value) } })
    }

    func includes(_ id: UUID) -> Bool { records[id] != nil }

    func add(_ id: UUID) {
        records[id] = Record()
        save()
    }

    func remove(_ id: UUID) {
        guard records.removeValue(forKey: id) != nil else { return }
        save()
    }

    /// The first marked event that has started and hasn't been shown at this start.
    func due(at now: Date, events: [ScheduleEvent]) -> ScheduleEvent? {
        events.filter { event in
            guard let record = records[event.id], !event.isAllDay, event.startDate <= now, now < event.endDate else { return false }
            if let until = record.delayedUntil, record.shownStart == event.startDate { return until <= now }
            return record.shownStart != event.startDate
        }.min { $0.startDate < $1.startDate }
    }

    /// When the next popup could be due.
    func nextTime(after now: Date, events: [ScheduleEvent]) -> Date? {
        events.compactMap { event -> Date? in
            guard let record = records[event.id], !event.isAllDay, event.endDate > now else { return nil }
            if let until = record.delayedUntil, record.shownStart == event.startDate { return until > now ? until : nil }
            return record.shownStart == event.startDate || event.startDate <= now ? nil : event.startDate
        }.min()
    }

    func didShow(_ event: ScheduleEvent) {
        records[event.id] = Record(shownStart: event.startDate)
        save()
    }

    func delay(_ event: ScheduleEvent, from now: Date) {
        records[event.id] = Record(shownStart: event.startDate, delayedUntil: now.addingTimeInterval(Self.delay))
        save()
    }

    /// Forgets events that ended over a day ago. Deleted events are removed when they're deleted.
    func prune(events: [ScheduleEvent], now: Date) {
        let ended = Set(events.filter { $0.endDate < now.addingTimeInterval(-86_400) }.map(\.id))
        let kept = records.filter { !ended.contains($0.key) }
        guard kept.count != records.count else { return }
        records = kept
        save()
    }

    private func save() {
        let value = Dictionary(uniqueKeysWithValues: records.map { ($0.key.uuidString, $0.value) })
        if value.isEmpty { defaults.removeObject(forKey: Self.key) }
        else if let data = try? JSONEncoder().encode(value) { defaults.set(data, forKey: Self.key) }
    }
}
