import Foundation
import Combine

/// Browsing owns its own snapshots; it never changes scheduling context or the main Calendar's date.
@MainActor
final class EdgeCalendarFeed: ObservableObject {
    @Published private(set) var events: [CalendarEventSnapshot] = []
    @Published private(set) var loading = false
    @Published private(set) var error: String?
    private var selection: Set<String> = []
    private var generation = 0

    func load(on day: Date, selectedIDs: Set<String>, calendar: Calendar = .autoupdatingCurrent,
              fetch: (DateInterval, Set<String>) async throws -> [CalendarEventSnapshot]) async {
        generation += 1
        let request = generation
        if selection != selectedIDs { events = []; selection = selectedIDs }
        error = nil
        guard !selectedIDs.isEmpty else { events = []; loading = false; return }
        loading = true
        let start = calendar.date(byAdding: .day, value: -1, to: calendar.startOfDay(for: day))!
        let end = calendar.date(byAdding: .day, value: 3, to: start)!
        do {
            let values = try await fetch(DateInterval(start: start, end: end), selectedIDs)
            guard generation == request, !Task.isCancelled else { return }
            events = values.filter { !$0.isOwnedSchedule && !$0.isOwnedAnchor && selectedIDs.contains($0.calendarID) }
            loading = false
        } catch {
            guard generation == request, !Task.isCancelled else { return }
            self.error = error.localizedDescription
            loading = false
        }
    }

    func suspend() {
        generation += 1
        loading = false
        // Permission loss must not leave previously readable external events on screen.
        events = []
        error = nil
    }
}
