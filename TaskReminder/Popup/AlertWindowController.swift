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
    private let quickTodoWindowID = "quick_todos"
    private let dailyPlanWindowID = "daily_plan"
    private let weeklyReportWindowID = "weekly_report"
    private let longTermDailyCheckWindowID = "long_term_daily_check"
    private let longTermWeeklyReviewWindowID = "long_term_weekly_review"
    private var popupStateGeneration: UInt = 0

    var isQuickTodoVisible: Bool {
        activeWindows[quickTodoWindowID]?.isVisible == true
    }

    var quickTodoPanel: NSPanel? {
        activeWindows[quickTodoWindowID]
    }

    var isDailyPlanVisible: Bool {
        activeWindows[dailyPlanWindowID]?.isVisible == true
    }

    var isCelebrationVisible: Bool {
        activeWindows["celebration"]?.isVisible == true
    }

    func hasBlockingPopup(excluding excludedID: String? = nil) -> Bool {
        activeWindows.contains { id, panel in
            id != excludedID && panel.isVisible
        }
    }
    
    func showTaskAlert(for task: TaskItem, onStart: @escaping (TaskItem) -> Bool, onUpdate: @escaping (TaskItem) -> Bool, onSnooze: @escaping (TaskItem) -> Bool, onComplete: @escaping (TaskItem) -> Bool) {
        guard activeWindows.count < maxWindows else { return }
        let id = task.id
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
            onSnooze: { [weak self] updatedTask in
                let accepted = onSnooze(updatedTask)
                if accepted { self?.closePopup(for: id) }
                return accepted
            },
            onComplete: { [weak self] updatedTask in
                let accepted = onComplete(updatedTask)
                if accepted { self?.closePopup(for: id) }
                return accepted
            }
        )
        let screen = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let size = NSSize(width: screen.width * 0.70, height: screen.height * 0.58)
        showPanel(id: id, view: view, size: size)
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
    
    func showDailyPlan(
        today: [TaskItem],
        later: [TaskItem],
        protectedAnchor: LongTermAnchor? = nil,
        onConfirm: @escaping ([TaskItem]) -> Void
    ) {
        let id = dailyPlanWindowID
        if let panel = activeWindows[id] {
            if panel.isVisible {
                WindowPresenter.bringToFront(panel, level: .modalPanel)
                return
            }
            activeWindows.removeValue(forKey: id)
        }
        let view = DailyPlanView(
            initialToday: today,
            initialLater: later,
            protectedAnchor: protectedAnchor,
            onConfirm: { [weak self] tasks in
                self?.closePopup(for: id)
                onConfirm(tasks)
            },
            onClose: { [weak self] in
                self?.closePopup(for: id)
            }
        )
        let screen = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        showPanel(id: id, view: view, size: NSSize(width: screen.width * 0.78, height: screen.height * 0.68))
    }
    
    func showCelebration(
        after delay: TimeInterval = 0,
        title: String = "Task Complete!",
        message: String = "Great job!",
        style: CelebrationStyle = .strong
    ) {
        guard SettingsManager.shared.settings.celebrationEnabled else { return }
        guard delay > 0 else {
            presentCelebration(title: title, message: message, style: style)
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            self?.presentCelebration(title: title, message: message, style: style)
        }
    }

    private func presentCelebration(
        title: String,
        message: String,
        style: CelebrationStyle
    ) {
        let id = "celebration"
        if activeWindows[id] != nil { activeWindows[id]?.close(); activeWindows.removeValue(forKey: id) }
        let view = CelebrationView(
            title: title,
            message: message,
            style: style,
            onComplete: { [weak self] in
            self?.closePopup(for: id)
        })
        showPanel(id: id, view: view, size: NSSize(width: 620, height: 420))
    }

    @discardableResult
    func showQuickTodoList(manual: Bool = false, onClose: @escaping () -> Void) -> Bool {
        if let panel = activeWindows[quickTodoWindowID] {
            if panel.isVisible {
                WindowPresenter.bringToFront(panel, level: .modalPanel)
                return false
            }
            activeWindows.removeValue(forKey: quickTodoWindowID)
            notifyDismissal(for: quickTodoWindowID)
        }
        let shouldDefer = QuickTodoReminderPolicy.shouldDeferForBlockingPopup(
            manual: manual,
            hasBlockingPopup: hasBlockingPopup(excluding: quickTodoWindowID)
        )
        guard !shouldDefer else { return false }

        let id = quickTodoWindowID
        let view = QuickTodoListView(onClose: { [weak self] in
            self?.closePopup(for: id)
        })
        dismissalHandlers[id] = onClose
        showPanel(
            id: id,
            view: view,
            size: NSSize(width: 440, height: 390),
            placement: .topLeft
        )
        return true
    }

    @discardableResult
    func showWeeklyReportPrompt(
        period: BehaviorReportPeriod,
        canLater: Bool,
        onView: @escaping () -> Void,
        onLater: @escaping () -> Void,
        onSkip: @escaping () -> Void
    ) -> Bool {
        guard activeWindows[weeklyReportWindowID] == nil,
              !hasBlockingPopup(excluding: weeklyReportWindowID) else { return false }
        let id = weeklyReportWindowID
        let view = WeeklyReportPromptView(
            period: period,
            canLater: canLater,
            onView: { [weak self] in self?.closePopup(for: id); onView() },
            onLater: { [weak self] in self?.closePopup(for: id); onLater() },
            onSkip: { [weak self] in self?.closePopup(for: id); onSkip() }
        )
        showPanel(id: id, view: view, size: NSSize(width: 560, height: 340))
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
        hidesOnDeactivate: Bool? = nil
    ) {
        guard Thread.isMainThread else {
            DispatchQueue.main.async {
                self.showPanel(
                    id: id,
                    view: view,
                    size: size,
                    placement: placement,
                    hidesOnDeactivate: hidesOnDeactivate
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
        let hostingView = NSHostingView(rootView: view)
        hostingView.frame = NSRect(origin: .zero, size: size)
        let panel = InteractivePanel(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        panel.isFloatingPanel = true
        panel.level = .modalPanel
        if let hidesOnDeactivate {
            panel.hidesOnDeactivate = hidesOnDeactivate
        }
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary]
        panel.titlebarAppearsTransparent = true
        panel.titleVisibility = .hidden
        panel.tabbingMode = .disallowed
        panel.isMovableByWindowBackground = true
        panel.isReleasedWhenClosed = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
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
