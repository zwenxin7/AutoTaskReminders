import Foundation

/// Moving a long-term session by hand. Calendar and the sidebar Calendar share these rules.
extension LongTermStore {
    @discardableResult
    func moveAnchor(_ old: LongTermAnchor, to interval: DateInterval, manual: Bool = true,
                    now: Date = Date()) -> Result<LongTermAnchor, LaterError> {
        guard let current = anchors.first(where: { $0.id == old.id }), current == old,
              [.planned, .needsReplan].contains(current.state) else {
            return .failure(LaterError("The focus block changed. Select it again."))
        }
        var value = old
        value.startDate = interval.start; value.endDate = interval.end
        value.isManuallyScheduled = manual ? true : nil
        value.state = .planned; value.reminderCount = 0; value.lastReminderAt = nil; value.updatedAt = now
        guard value.startDate >= now, interval.duration >= 25 * 60, saveAnchor(value) else {
            return .failure(LaterError(calendarError ?? "Choose a future time and at least 25 minutes."))
        }
        return .success(anchors.first { $0.id == value.id } ?? value)
    }

    /// Puts back the session exactly as it was, if nothing has changed it since the move.
    func restoreAnchor(_ saved: LongTermAnchor, to original: LongTermAnchor) -> String? {
        guard let current = anchors.first(where: { $0.id == saved.id }),
              current.startDate == saved.startDate, current.endDate == saved.endDate, current.state == saved.state,
              current.reminderCount == saved.reminderCount, current.lastReminderAt == saved.lastReminderAt,
              current.activeSeconds == saved.activeSeconds else {
            return "This session has changed, so it can't be undone. You can still edit it in Calendar."
        }
        var value = original
        value.updatedAt = Date()
        return saveAnchor(value) ? nil : (calendarError ?? "The previous time could not be restored. Try again.")
    }
}
