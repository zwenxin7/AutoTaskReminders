import AppKit

struct EdgeDeadlineDay: Identifiable, Equatable {
    let date: Date
    var tasks: [TaskItem]
    var id: Date { date }
}

enum EdgeDeadlineRules {
    static let dayCount = 7
    static let collapsedTaskLimit = 3

    /// Calendar-day membership deliberately includes timed deadlines earlier today.
    /// The existing Dashboard keeps its separate, earlier-overdue section.
    static func days(
        tasks: [TaskItem], now: Date, calendar: Calendar = .autoupdatingCurrent
    ) -> [EdgeDeadlineDay] {
        let start = calendar.startOfDay(for: now)
        var result = (0..<dayCount).compactMap { offset -> EdgeDeadlineDay? in
            calendar.date(byAdding: .day, value: offset, to: start)
                .map { EdgeDeadlineDay(date: $0, tasks: []) }
        }
        guard let end = calendar.date(byAdding: .day, value: dayCount, to: start) else { return result }
        var seen = Set<String>()
        let entries = tasks.compactMap { task -> (TaskItem, Date)? in
            guard !task.isCompleted,
                  let deadline = DeadlineColumnRules.deadline(for: task, calendar: calendar),
                  deadline >= start, deadline < end,
                  seen.insert(task.id).inserted else { return nil }
            return (task, deadline)
        }.sorted { lhs, rhs in
            lhs.1 == rhs.1 ? lhs.0.id < rhs.0.id : lhs.1 < rhs.1
        }
        for (task, deadline) in entries {
            let date = calendar.startOfDay(for: deadline)
            if let index = result.firstIndex(where: { $0.date == date }) {
                result[index].tasks.append(task)
            }
        }
        return result
    }

    static func progress(_ value: Double) -> Double {
        value.isFinite ? min(1, max(0, value)) : 0
    }
}

enum EdgeDeadlineLayout {
    static let rowHeight: CGFloat = 28
    static let dateWidth: CGFloat = 43
    static let timeColumnWidth: CGFloat = 44
    static let hoverDelay: TimeInterval = 0.5
    static let leaveDelay: TimeInterval = 0.12
    static let animationDuration: TimeInterval = 0.34
    static let collapseDuration: TimeInterval = 0.26

    static func dayHeight(viewportHeight: CGFloat, taskCount: Int, expanded: Bool) -> CGFloat {
        let viewport = viewportHeight.isFinite ? max(0, viewportHeight) : 0
        let baseline = max(rowHeight * 3 + 1, viewport / CGFloat(EdgeDeadlineRules.dayCount))
        return expanded ? max(baseline, CGFloat(max(0, taskCount)) * rowHeight + 1) : baseline
    }

    static func handleFrame(in screen: NSRect) -> NSRect {
        let height = min(88, screen.height)
        return NSRect(x: screen.minX, y: screen.midY - height / 2,
                      width: min(18, screen.width), height: height)
    }

    static func drawerFrame(in available: NSRect) -> NSRect {
        let horizontalMargin = min(8, available.width / 4)
        let verticalMargin = min(12, available.height / 4)
        let width = min(max(248, available.width / 6), 360, available.width - 2 * horizontalMargin)
        return NSRect(x: available.minX + horizontalMargin,
                      y: available.minY + verticalMargin,
                      width: width, height: available.height - 2 * verticalMargin)
    }
}
