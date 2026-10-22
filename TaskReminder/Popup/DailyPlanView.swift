import SwiftUI

/// Compatibility host for callers compiled against the old daily view.
/// All planning now uses the same Calendar workspace and persistence.
struct DailyPlanView: View {
    let initialToday: [TaskItem]
    let initialLater: [TaskItem]
    let onConfirm: ([TaskItem]) -> Void
    let onClose: () -> Void
    var body: some View { WeeklyCalendarView() }
}
