#if os(iOS)
import ActivityKit
import Foundation

@MainActor
final class PhoneLiveActivities {
    private var desired: PhoneFocusSession?
    private var dirty = false
    private var work: Task<Void, Never>?

    func reconcile(with session: PhoneFocusSession?) {
        desired = session
        dirty = true
        guard work == nil else { return }
        work = Task {
            defer { work = nil }
            while dirty {
                dirty = false
                await update(desired)
            }
        }
    }

    private func update(_ session: PhoneFocusSession?) async {
        let activities = Activity<PhoneFocusAttributes>.activities
        let enabled = ActivityAuthorizationInfo().areActivitiesEnabled
        let now = Date()
        let id = enabled && (session?.remaining(at: now) ?? 0) > 0 ? session?.id : nil
        var match: Activity<PhoneFocusAttributes>?
        for activity in activities {
            if activity.attributes.sessionID == id && match == nil { match = activity }
            else { await activity.end(nil, dismissalPolicy: .immediate) }
        }
        guard let session, id == session.id, desired?.id == id else { return }
        let state = PhoneFocusAttributes.ContentState(begins: session.interval?.lowerBound, ends: session.interval?.upperBound,
                                                       remaining: Int(session.remaining(at: now).rounded(.up)))
        let content = ActivityContent(state: state, staleDate: session.interval?.upperBound)
        if let match {
            if match.content.state != state { await match.update(content) }
        } else {
            _ = try? Activity.request(
                attributes: PhoneFocusAttributes(sessionID: session.id, title: String(session.title.prefix(120))),
                content: content, pushType: nil
            )
        }
    }
}
#endif
