import SwiftUI
import AppKit

extension Notification.Name {
    static let taskReminderBlockingPopupsDidClear = Notification.Name(
        "TaskReminder.BlockingPopupsDidClear"
    )
}

class AlertWindowController: NSObject, NSWindowDelegate {
    private enum PanelPlacement {
        case center
        case topLeft
    }

    static let shared = AlertWindowController()
    private var activeWindows: [String: NSPanel] = [:]
    private var dismissalHandlers: [String: () -> Void] = [:]
    private let maxWindows = 3
    private let dailyPlanWindowID = "daily_plan"
    private var dailyPlanPresentationDate: Date?
    private let longTermDailyCheckWindowID = "long_term_daily_check"
    private let longTermWeeklyReviewWindowID = "long_term_weekly_review"
    private let longTermTargetReviewWindowID = "long_term_target_review"
    private var popupStateGeneration: UInt = 0

    @MainActor var isDailyPlanVisible: Bool {
        WeeklyCalendarWindowController.shared.isVisible
    }

    var isCelebrationVisible: Bool {
        activeWindows["celebration"]?.isVisible == true
    }

    func hasBlockingPopup(excluding excludedID: String? = nil) -> Bool {
        activeWindows.contains { id, panel in
            id != excludedID && panel.isVisible
        }
    }

    /// Any popup waiting for an answer, shown or hidden (one ordered out while the user was away
    /// still counts). The momentum nudge never stacks on one of these.
    func hasPendingPopup(excluding excludedID: String? = nil) -> Bool {
        activeWindows.keys.contains { $0 != excludedID }
    }

    @MainActor
    func restorePendingPopupsAfterUserReturn() {
        guard AppHealthState.shared.canPresentAutomatically,
              CalendarDetector.shared.isWithinActiveTime(),
              !CalendarDetector.shared.isInDNDPeriod() else { return }
        if let date = dailyPlanPresentationDate,
           !Calendar.current.isDateInToday(date) {
            closePopup(for: dailyPlanWindowID)
        }
        for (id, panel) in activeWindows where id != "celebration" {
            WindowPresenter.bringToFront(panel, level: .modalPanel)
        }
    }
    
    @discardableResult
    @MainActor
    func showTaskAlert(for task: TaskItem, onStart: @escaping (TaskItem) -> Bool, onUpdate: @escaping (TaskItem) -> Bool, onSnooze: @escaping (TaskItem, Int) -> Bool, onComplete: @escaping (TaskItem) -> Bool, onShuffle: ((String) -> TaskItem?)? = nil, plannedBlock: DailyPlanBlock? = nil, later: ReminderLater? = nil) -> Bool {
        guard activeWindows.count < maxWindows else { return false }
        let id = task.id
        let closingLater = later.map { later in
            ReminderLater(movingBlock: later.movingBlock, isMissed: later.isMissed, coordinator: later.coordinator) {
                [weak self] slot, request, edits, fromKeyboard in
                let error = later.schedule(slot, request, edits, fromKeyboard)
                if error == nil { self?.closePopup(for: id) }
                return error
            }
        }
        let view = TaskAlertView(
            task: task,
            onStart: { [weak self] updatedTask in
                let accepted = onStart(updatedTask)
                if accepted { self?.closePopup(for: id) }
                return accepted
            },
            onUpdate: { [weak self] updatedTask in
                let accepted = onUpdate(updatedTask)
                if accepted { self?.closePopup(for: id) }
                return accepted
            },
            onSnooze: { [weak self] updatedTask, minutes in
                let accepted = onSnooze(updatedTask, minutes)
                if accepted { self?.closePopup(for: id) }
                return accepted
            },
            onComplete: { [weak self] updatedTask in
                let accepted = onComplete(updatedTask)
                if accepted { self?.closePopup(for: id) }
                return accepted
            },
            onShuffle: onShuffle,
            plannedBlock: plannedBlock,
            later: closingLater
        )
        let screen = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let width = ReminderAlertSizing.width(in: screen)
        let fitted = FittingReminderAlert(width: width, onHeightChange: { [weak self] height in
            self?.resizeTaskAlert(id: id, contentHeight: height)
        }) { view }
        showPanel(id: id, view: fitted, size: NSSize(width: width, height: 330), tracksContentSize: true)
        return activeWindows[id]?.isVisible == true
    }

    private func resizeTaskAlert(id: String, contentHeight: CGFloat) {
        guard let panel = activeWindows[id], panel.isVisible,
              let screen = panel.screen?.visibleFrame ?? NSScreen.main?.visibleFrame else { return }
        let frame = ReminderAlertSizing.frame(for: panel.frame, contentHeight: contentHeight, in: screen)
        guard abs(panel.frame.height - frame.height) > 0.5 else { return }
        panel.setFrame(frame, display: true)
    }
    
    func showHabitAlert(for habit: HabitItem, onStart: @escaping (HabitItem) -> Void, onSkip: @escaping (HabitItem) -> Void, onComplete: @escaping (HabitItem) -> Void) {
        guard activeWindows.count < maxWindows else { return }
        let id = habit.id.uuidString
        let view = HabitAlertView(
            habit: habit,
            onStart: { [weak self] in
                self?.closePopup(for: id)
                onStart(habit)
            },
            onSkip: { [weak self] in
                self?.closePopup(for: id)
                onSkip(habit)
            },
            onComplete: { [weak self] in
                self?.closePopup(for: id)
                onComplete(habit)
            }
        )
        showPanel(id: id, view: view, size: NSSize(width: 520, height: 360))
    }

    func showLongTermDailyCheck(
        anchor: LongTermAnchor,
        onConfirm: @escaping () -> Void,
        onMove: @escaping () -> Void
    ) {
        guard activeWindows[longTermDailyCheckWindowID] == nil,
              !hasBlockingPopup() else { return }
        let id = longTermDailyCheckWindowID
        let view = LongTermDailyCheckView(
            anchor: anchor,
            onConfirm: { [weak self] in self?.closePopup(for: id); onConfirm() },
            onMove: { [weak self] in self?.closePopup(for: id); onMove() }
        )
        showPanel(id: id, view: view, size: NSSize(width: 500, height: 290))
    }

    /// Suggests the next session. Start, snooze and dismiss each close the card.
    @MainActor
    func showMomentumNudge(id: String, message: String, next: NextUp, canSnooze: Bool,
                           onStart: @escaping () -> Void, onSnooze: @escaping () -> Void,
                           onDismiss: @escaping () -> Void) {
        guard activeWindows[id] == nil else { return }
        let view = MomentumNudgeView(
            message: message, next: next, canSnooze: canSnooze,
            onStart: { [weak self] in self?.closePopup(for: id); onStart() },
            onSnooze: { [weak self] in self?.closePopup(for: id); onSnooze() },
            onDismiss: { [weak self] in self?.closePopup(for: id); onDismiss() })
        showPanel(id: id, view: view, size: NSSize(width: 340, height: 170), tracksContentSize: true)
    }

    func showLongTermWeeklyReview(
        taskCount: Int,
        onReview: @escaping () -> Void,
        onLater: @escaping () -> Void
    ) {
        guard activeWindows[longTermWeeklyReviewWindowID] == nil,
              !hasBlockingPopup() else { return }
        let id = longTermWeeklyReviewWindowID
        let view = LongTermWeeklyReviewPromptView(
            taskCount: taskCount,
            onReview: { [weak self] in self?.closePopup(for: id); onReview() },
            onLater: { [weak self] in self?.closePopup(for: id); onLater() }
        )
        showPanel(id: id, view: view, size: NSSize(width: 540, height: 280))
    }

    func showLongTermTargetReview(
        report: TargetDateReviewReport,
        onPlan: @escaping () -> Void
    ) {
        guard activeWindows[longTermTargetReviewWindowID] == nil,
              !hasBlockingPopup() else { return }
        let id = longTermTargetReviewWindowID
        let view = LongTermTargetReviewView(
            report: report,
            onClose: { [weak self] in self?.closePopup(for: id) },
            onPlan: { [weak self] in self?.closePopup(for: id); onPlan() }
        )
        showPanel(id: id, view: view, size: NSSize(width: 640, height: 540))
    }
    
    func showTaskForm(
        for task: TaskItem,
        onSave: @escaping (TaskItem, LongTermPlanDraft?) -> Bool,
        onMoveToQuickTodos: @escaping () async throws -> Void,
        onSkip: @escaping () -> Void
    ) {
        let id = "form_\(task.id)"
        let view = TaskFormView(
            task: task,
            onSave: { [weak self] t, draft in
                let accepted = onSave(t, draft)
                if accepted {
                    self?.closePopup(for: id)
                }
                return accepted
            },
            onMoveToQuickTodos: { [weak self] in
                try await onMoveToQuickTodos()
                self?.closePopup(for: id)
            },
            onSkip: { [weak self] in
                self?.closePopup(for: id)
                onSkip()
            }
        )
        showPanel(
            id: id,
            view: view,
            size: NSSize(width: 560, height: 720),
            hidesOnDeactivate: false
        )
    }
    
    func showSummary(tasks: [TaskItem], onStart: @escaping (TaskItem) -> Void, onUpdate: @escaping (TaskItem) -> Void, onComplete: @escaping (TaskItem) -> Void) {
        let id = "summary"
        if activeWindows[id] != nil { activeWindows[id]?.close(); activeWindows.removeValue(forKey: id) }
        let view = SummaryPopupView(
            tasks: tasks,
            onClose: { [weak self] in self?.closePopup(for: id) },
            onStart: onStart,
            onUpdate: onUpdate,
            onComplete: onComplete
        )
        showPanel(id: id, view: view, size: NSSize(width: 640, height: 620))
    }
    
    @MainActor func showDailyPlan(
        today: [TaskItem],
        later: [TaskItem],
        onConfirm: @escaping ([TaskItem]) -> Void
    ) {
        // Compatibility entry point: the persistent Calendar is not a reminder-blocking popup.
        WeeklyCalendarWindowController.shared.showWindow(on: Date(), view: .day, showTasks: true)
    }
    
    func showCelebration(
        after delay: TimeInterval = 0,
        title: String = "Task Complete!",
        message: String = "Great job!",
        style: CelebrationStyle = .strong,
        reminderListIdentifier: String? = nil,
        nextUp: CelebrationNextUp? = nil
    ) {
        guard SettingsManager.shared.settings.celebrationEnabled else { return }
        guard delay > 0 else {
            presentCelebration(title: title, message: message, style: style,
                               reminderListIdentifier: reminderListIdentifier, nextUp: nextUp)
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            self?.presentCelebration(title: title, message: message, style: style,
                                     reminderListIdentifier: reminderListIdentifier, nextUp: nextUp)
        }
    }

    private func presentCelebration(
        title: String,
        message: String,
        style: CelebrationStyle,
        reminderListIdentifier: String?,
        nextUp: CelebrationNextUp? = nil
    ) {
        let id = "celebration"
        if activeWindows[id] != nil { activeWindows[id]?.close(); activeWindows.removeValue(forKey: id) }
        let view = CelebrationView(
            title: title,
            message: message,
            style: style,
            reminderListIdentifier: reminderListIdentifier,
            nextUp: nextUp.map { next in
                CelebrationNextUp(title: next.title, detail: next.detail) { [weak self] in
                    self?.closePopup(for: id)
                    next.start()
                }
            },
            onComplete: { [weak self] in
            self?.closePopup(for: id)
        })
        showPanel(id: id, view: view, size: NSSize(width: 620, height: 420))
    }

    static func eventPopupID(_ id: UUID) -> String { "event-\(id.uuidString)" }

    /// Returns false when too many popups are open.
    @discardableResult
    func showEventReminder(_ event: ScheduleEvent, onDelay: @escaping () -> Void, onDismiss: @escaping () -> Void) -> Bool {
        let id = Self.eventPopupID(event.id)
        guard activeWindows[id] != nil || activeWindows.count < maxWindows else { return false }
        let view = EventReminderView(
            event: event,
            onDelay: { [weak self] in self?.closePopup(for: id); onDelay() },
            onDismiss: { [weak self] in self?.closePopup(for: id); onDismiss() })
        showPanel(id: id, view: view, size: NSSize(width: 360, height: 150), tracksContentSize: true)
        return true
    }

    func closePopup(for id: String) {
        if let panel = activeWindows[id] {
            let wasBlocking = panel.isVisible
            activeWindows.removeValue(forKey: id)
            notifyDismissal(for: id)
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.2
                panel.animator().alphaValue = 0
            }, completionHandler: { [weak self] in
                panel.close()
                if wasBlocking {
                    self?.scheduleBlockingPopupsClearedNotification()
                }
            })
        }
    }
    
    func closeAllPopups() {
        for id in Array(activeWindows.keys) {
            closePopup(for: id)
        }
    }

    func windowWillClose(_ notification: Notification) {
        guard let panel = notification.object as? NSPanel,
              let id = activeWindows.first(where: { $0.value === panel })?.key else {
            return
        }
        let wasBlocking = panel.isVisible
        activeWindows.removeValue(forKey: id)
        notifyDismissal(for: id)
        if wasBlocking {
            scheduleBlockingPopupsClearedNotification()
        }
    }

    private func notifyDismissal(for id: String) {
        let handler = dismissalHandlers.removeValue(forKey: id)
        handler?()
    }

    private func scheduleBlockingPopupsClearedNotification() {
        popupStateGeneration &+= 1
        let generation = popupStateGeneration
        DispatchQueue.main.async { [weak self] in
            guard let self,
                  self.popupStateGeneration == generation,
                  !self.hasBlockingPopup() else { return }
            NotificationCenter.default.post(
                name: .taskReminderBlockingPopupsDidClear,
                object: self
            )
        }
    }
    
    private func showPanel<T: View>(
        id: String,
        view: T,
        size: NSSize,
        placement: PanelPlacement = .center,
        hidesOnDeactivate: Bool = false,
        tracksContentSize: Bool = false
    ) {
        guard Thread.isMainThread else {
            DispatchQueue.main.async {
                self.showPanel(
                    id: id,
                    view: view,
                    size: size,
                    placement: placement,
                    hidesOnDeactivate: hidesOnDeactivate,
                    tracksContentSize: tracksContentSize
                )
            }
            return
        }
        if activeWindows[id] != nil {
            if let panel = activeWindows[id] {
                WindowPresenter.bringToFront(panel, level: .modalPanel)
            }
            return
        }
        // One popup at a time: a reminder, form or celebration replaces a momentum nudge.
        if id != MomentumCoordinator.popupID, activeWindows[MomentumCoordinator.popupID] != nil {
            closePopup(for: MomentumCoordinator.popupID)
            Task { @MainActor in MomentumCoordinator.shared.otherPopupShown() }
        }
        let hostingView = NSHostingView(rootView: view)
        if tracksContentSize { hostingView.sizingOptions = [] }
        hostingView.frame = NSRect(origin: .zero, size: size)
        let panel = InteractivePanel(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isFloatingPanel = true
        panel.level = .modalPanel
        panel.hidesOnDeactivate = hidesOnDeactivate
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary]
        panel.tabbingMode = .disallowed
        // Background window dragging steals the mouse drag from Plan Today's task cards.
        panel.isMovableByWindowBackground = id != dailyPlanWindowID
        panel.isReleasedWhenClosed = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        // SwiftUI draws the rounded surface and shadow; avoid a second system outline.
        panel.hasShadow = false
        panel.delegate = self
        panel.contentView = hostingView
        if let screen = NSScreen.main?.visibleFrame {
            switch placement {
            case .center:
                panel.setFrameOrigin(NSPoint(
                    x: screen.midX - size.width / 2,
                    y: screen.midY - size.height / 2
                ))
            case .topLeft:
                panel.setFrameOrigin(NSPoint(
                    x: screen.minX + 24,
                    y: screen.maxY - size.height - 24
                ))
            }
        } else {
            panel.center()
        }
        panel.alphaValue = 0
        activeWindows[id] = panel
        WindowPresenter.bringToFront(panel, level: .modalPanel)
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.15
            panel.animator().alphaValue = 1.0
        }
    }

    func popupHidesOnDeactivateForTesting(id: String) -> Bool? {
        activeWindows[id]?.hidesOnDeactivate
    }
}
