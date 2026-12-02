import SwiftUI

/// Tasks close enough to share one marker, which sits at the first task's position.
struct PriorityGraphMarker: Identifiable, Equatable {
    let point: CGPoint
    var tasks: [TaskItem]
    var id: String { tasks[0].id }
}

enum PriorityGraphQuadrant: String, CaseIterable {
    case prioritize = "Prioritize"
    case handleSoon = "Handle soon"
    case makeTime = "Make time"
    case canWait = "Can wait"

    /// Uses the dashed lines shown by PriorityMapView.
    init(_ assessment: PriorityAssessment) {
        if assessment.importance >= 0.5 {
            self = assessment.urgency >= 0.5 ? .prioritize : .makeTime
        } else {
            self = assessment.urgency >= 0.5 ? .handleSoon : .canWait
        }
    }
}

/// Dashboard's priority map. Its axes match PriorityMapView.
enum PriorityGraphRules {
    static let height: CGFloat = 270
    /// Beside Focus, the map grows up to this height to match it.
    static let maximumHeight: CGFloat = 480
    /// Keeps markers fully visible at the edges without changing their saved positions.
    static let inset: CGFloat = 11
    /// Markers are never closer than this, so none covers another.
    static let spacing: CGFloat = 22
    /// How close the pointer must be to a marker.
    static let reach: CGFloat = 24

    static func point(for assessment: PriorityAssessment, in size: CGSize) -> CGPoint {
        CGPoint(x: min(max(assessment.importance * size.width, inset), max(inset, size.width - inset)),
                y: min(max((1 - assessment.urgency) * size.height, inset), max(inset, size.height - inset)))
    }

    static func assessment(at point: CGPoint, in size: CGSize) -> PriorityAssessment {
        PriorityAssessment(importance: point.x / max(size.width, 1), urgency: 1 - point.y / max(size.height, 1))
    }

    /// `tasks` must be in priority order. Tasks without a position aren't included.
    static func markers(for tasks: [TaskItem], drafts: [String: PriorityAssessment],
                        in size: CGSize) -> [PriorityGraphMarker] {
        guard size.width > 0, size.height > 0 else { return [] }
        var result: [PriorityGraphMarker] = []
        for task in tasks {
            guard let assessment = drafts[task.id] ?? task.priorityAssessment else { continue }
            let point = point(for: assessment, in: size)
            let closest = result.indices.min { distance(result[$0].point, point) < distance(result[$1].point, point) }
            if let closest, distance(result[closest].point, point) < spacing {
                result[closest].tasks.append(task)
            } else {
                result.append(PriorityGraphMarker(point: point, tasks: [task]))
            }
        }
        return result
    }

    /// The current marker is kept on a near tie, so the card doesn't flicker between two markers.
    static func nearest(to location: CGPoint, in markers: [PriorityGraphMarker],
                        current: String?) -> PriorityGraphMarker? {
        markers
            .map { (marker: $0, distance: distance($0.point, location) - ($0.id == current ? 2 : 0)) }
            .filter { $0.distance < reach }
            .min { $0.distance < $1.distance }?.marker
    }

    /// Left and Right go through every marker by importance, and Up and Down by urgency.
    static func next(from id: String?, _ direction: MoveCommandDirection,
                     in markers: [PriorityGraphMarker]) -> String? {
        let across = direction == .left || direction == .right
        let ids = markers.sorted {
            let a = across ? [$0.point.x, $0.point.y] : [$0.point.y, $0.point.x]
            let b = across ? [$1.point.x, $1.point.y] : [$1.point.y, $1.point.x]
            return a == b ? $0.id < $1.id : a.lexicographicallyPrecedes(b)
        }.map(\.id)
        return next(from: id, step: direction == .left || direction == .up ? -1 : 1, in: ids)
    }

    static func next(from id: String?, step: Int, in ids: [String]) -> String? {
        guard let id, let index = ids.firstIndex(of: id) else { return ids.first }
        return ids[(index + step + ids.count) % ids.count]
    }

    /// Shows the card above its marker when it fits, then below, then at either side.
    static func cardOrigin(for size: CGSize, marker: CGPoint, in bounds: CGRect) -> CGPoint {
        let gap = inset + 8
        func clamp(_ value: CGFloat, _ low: CGFloat, _ high: CGFloat) -> CGFloat { min(max(value, low), max(low, high)) }
        let x = clamp(marker.x - size.width / 2, bounds.minX, bounds.maxX - size.width)
        let y = clamp(marker.y - size.height / 2, bounds.minY, bounds.maxY - size.height)
        if marker.y - gap - size.height >= bounds.minY { return CGPoint(x: x, y: marker.y - gap - size.height) }
        if marker.y + gap + size.height <= bounds.maxY { return CGPoint(x: x, y: marker.y + gap) }
        if marker.x + gap + size.width <= bounds.maxX { return CGPoint(x: marker.x + gap, y: y) }
        if marker.x - gap - size.width >= bounds.minX { return CGPoint(x: marker.x - gap - size.width, y: y) }
        return CGPoint(x: x, y: clamp(marker.y + gap, bounds.minY, bounds.maxY - size.height))
    }

    static func distance(_ a: CGPoint, _ b: CGPoint) -> CGFloat { hypot(a.x - b.x, a.y - b.y) }
}
