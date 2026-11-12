import AppKit
import SwiftUI
import Combine

/// Always-active tracking keeps passive panels usable over a different foreground app.
private final class EdgeDeadlineHostingView<Content: View>: NSHostingView<Content> {
    var entered: (() -> Void)?
    var exited: (() -> Void)?
    private var hoverArea: NSTrackingArea?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverArea { removeTrackingArea(hoverArea) }
        let area = NSTrackingArea(rect: .zero,
            options: [.activeAlways, .mouseEnteredAndExited, .inVisibleRect], owner: self)
        addTrackingArea(area)
        hoverArea = area
    }

    override func mouseEntered(with event: NSEvent) { entered?() }
    override func mouseExited(with event: NSEvent) { exited?() }
}

@MainActor
final class EdgeDeadlinesWindowController: NSObject, NSWindowDelegate {
    static let shared = EdgeDeadlinesWindowController()
    let presentation = EdgeDeadlinePresentation()

    private let health: AppHealthState
    private let lookupTask: @MainActor (String) -> TaskItem?
    private let performStart: @MainActor (TaskItem) -> Bool
    private let lookupBlock: @MainActor (String) -> DailyPlanBlock?
    private let lookupAnchor: @MainActor (UUID) -> LongTermAnchor?
    private let performCalendarStart: @MainActor (TaskItem, String?, UUID?) -> Bool
    private let isSessionOpen: @MainActor (String) -> Bool
    private let failureMessage: @MainActor () -> String
    private let screens: @MainActor () -> [NSScreen]
    private var handles: [UInt32: NSPanel] = [:]
    private var drawer: NSPanel?
    private var displayID: UInt32?
    private var subscriptions = Set<AnyCancellable>()
    private var observers: [NSObjectProtocol] = []
    private var openWork: DispatchWorkItem?
    private var closeWork: DispatchWorkItem?
    private var generation: UInt = 0
    private var started = false

    init(
        health: AppHealthState? = nil,
        lookupTask: @escaping @MainActor (String) -> TaskItem? = { ReminderSyncEngine.shared.task(withID: $0) },
        performStart: @escaping @MainActor (TaskItem) -> Bool = { TaskScheduler.shared.startTask($0) },
        lookupBlock: @escaping @MainActor (String) -> DailyPlanBlock? = { DailyPlanManager.shared.scheduledBlock(id: $0) },
        lookupAnchor: @escaping @MainActor (UUID) -> LongTermAnchor? = { id in LongTermStore.shared.anchors.first { $0.id == id } },
        performCalendarStart: @escaping @MainActor (TaskItem, String?, UUID?) -> Bool = { task, blockID, anchorID in
            TaskScheduler.shared.startTask(task, longTermAnchorID: anchorID, plannedTaskID: blockID == nil ? nil : task.id, plannedBlockID: blockID)
        },
        isSessionOpen: @escaping @MainActor (String) -> Bool = { MiniProgressController.shared.hasMiniWindow(for: $0) },
        failureMessage: @escaping @MainActor () -> String = {
            ReminderSyncEngine.shared.lastSyncError ?? "Could not start the task. Try again."
        },
        screens: @escaping @MainActor () -> [NSScreen] = { NSScreen.screens }
    ) {
        self.health = health ?? .shared
        self.lookupTask = lookupTask
        self.performStart = performStart
        self.lookupBlock = lookupBlock
        self.lookupAnchor = lookupAnchor
        self.performCalendarStart = performCalendarStart
        self.isSessionOpen = isSessionOpen
        self.failureMessage = failureMessage
        self.screens = screens
        super.init()
    }

    func start() {
        guard !started else { return }
        started = true
        health.$lifecycle.combineLatest(health.$isUserSessionAvailable)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _, _ in self?.refreshAvailability() }
            .store(in: &subscriptions)
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
            object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in self?.refreshScreens() }
            })
        for name in [Notification.Name.NSCalendarDayChanged, .NSSystemTimeZoneDidChange,
                     Notification.Name("NSSystemClockDidChangeNotification")] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in self?.presentation.refreshClock() }
            })
        }
        refreshAvailability()
    }

    func stop() {
        started = false
        closeDrawer(animated: false)
        handles.values.forEach { $0.orderOut(nil) }
        handles.removeAll()
        subscriptions.removeAll()
        observers.forEach(NotificationCenter.default.removeObserver)
        observers.removeAll()
    }

    /// Uses the same session owner as Dashboard. No snapshot, progress draft or timer is copied.
    @discardableResult
    func startTask(id: String) -> Bool {
        guard health.lifecycle == .running, health.isUserSessionAvailable,
              health.canUseLocalData, health.hasReminderSnapshot else {
            presentation.actionError = "Tasks are not ready yet. Try again after loading finishes."
            return false
        }
        guard let task = lookupTask(id), !task.isCompleted else {
            presentation.actionError = "This task is no longer available. The list will update after syncing."
            return false
        }
        guard performStart(task) else {
            presentation.actionError = failureMessage()
            return false
        }
        presentation.actionError = nil
        closeDrawer(animated: false)
        return true
    }

    /// Re-resolve the selected block, never fall back to another session of this task.
    @discardableResult
    func startCalendarEntry(_ entry: EdgeCalendarEntry) -> Bool {
        let taskID: String
        var blockID: String?
        var anchorID: UUID?
        switch entry.source {
        case .event: return false
        case .deadline(let id): return startTask(id: id)
        case .planned(let id, let block):
            taskID = id; blockID = block
            guard let value = lookupBlock(block), value.taskID == id, [.pending, .started].contains(value.state) else {
                presentation.actionError = "This planned session changed or was removed. Select it again after the calendar updates."
                return false
            }
        case .anchor(let id, let anchor):
            taskID = id; anchorID = anchor
            guard let value = lookupAnchor(anchor), value.reminderID == id, [.planned, .started].contains(value.state) else {
                presentation.actionError = "This planned session is no longer available."
                return false
            }
        }
        guard health.canPresentAutomatically, health.hasReminderSnapshot else {
            presentation.actionError = "Tasks are not ready yet. Try again after loading finishes."
            return false
        }
        guard let task = lookupTask(taskID), !task.isCompleted else {
            presentation.actionError = "This task is no longer available."
            return false
        }
        guard !isSessionOpen(taskID) else {
            presentation.actionError = "This task already has an open session. Use its popup, or close it before starting this planned block."
            return false
        }
        guard performCalendarStart(task, blockID, anchorID) else {
            presentation.actionError = failureMessage()
            return false
        }
        presentation.actionError = nil
        closeDrawer(animated: false)
        return true
    }

    func handleActiveSpaceChange() {
        closeDrawer(animated: false)
        guard started, isAvailable else { return }
        let current = generation
        // AppKit may finish ordering the destination Space after its notification arrives.
        // A later close, sleep, screen change or explicit open owns the newer generation.
        for delay in [0.15, 0.5, 1.0] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let self, self.started, self.isAvailable, self.generation == current else { return }
                self.refreshScreens()
            }
        }
    }

    func windowDidResignKey(_ notification: Notification) {
        if notification.object as? NSWindow === drawer { closeDrawer() }
    }

    private var isAvailable: Bool {
        health.lifecycle == .running && health.isUserSessionAvailable
    }

    private func refreshAvailability() {
        guard started else { return }
        if isAvailable {
            presentation.refreshClock()
            refreshScreens()
        } else {
            closeDrawer(animated: false)
            handles.values.forEach { $0.orderOut(nil) }
        }
    }

    private func screenID(_ screen: NSScreen) -> UInt32? {
        (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
    }

    private func refreshScreens() {
        guard started else { return }
        let current = Dictionary(uniqueKeysWithValues: screens().compactMap { screen -> (UInt32, NSScreen)? in
            screenID(screen).map { ($0, screen) }
        })
        for id in Array(handles.keys) where current[id] == nil {
            handles.removeValue(forKey: id)?.orderOut(nil)
        }
        if let displayID, current[displayID] == nil { closeDrawer(animated: false) }
        for (id, screen) in current {
            let panel: NSPanel
            if let existing = handles[id] { panel = existing }
            else {
                panel = makePanel()
                let view = EdgeDeadlineHostingView(rootView: EdgeDeadlineHandleView { [weak self] in
                    self?.openDrawer(on: id, keyboard: true)
                })
                view.entered = { [weak self] in self?.scheduleOpen(on: id) }
                view.exited = { [weak self] in self?.scheduleClose() }
                panel.contentView = view
                handles[id] = panel
            }
            panel.setFrame(EdgeDeadlineLayout.handleFrame(in: screen.frame), display: true)
            if isAvailable { panel.orderFrontRegardless() }
        }
        if presentation.isPresented, let displayID, let screen = current[displayID] {
            drawer?.setFrame(EdgeDeadlineLayout.drawerFrame(in: screen.visibleFrame), display: true)
        }
    }

    private func makePanel() -> NSPanel {
        let panel = InteractivePanel(contentRect: .zero,
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.collectionBehavior = MiniProgressWindowPolicy.collectionBehavior
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.isMovable = false
        panel.animationBehavior = .none
        return panel
    }

    private func scheduleOpen(on id: UInt32) {
        openWork?.cancel(); closeWork?.cancel()
        let current = generation
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.generation == current else { return }
            self.openDrawer(on: id, keyboard: false)
        }
        openWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.16, execute: work)
    }

    private func openDrawer(on id: UInt32, keyboard: Bool) {
        guard started, isAvailable, let screen = screens().first(where: { screenID($0) == id }) else { return }
        openWork?.cancel(); closeWork?.cancel(); generation &+= 1
        if drawer == nil {
            let panel = makePanel()
            panel.hasShadow = true
            panel.delegate = self
            let view = EdgeDeadlineHostingView(rootView: EdgeDeadlinesView(
                presentation: presentation,
                onStart: { [weak self] in _ = self?.startTask(id: $0) },
                onStartCalendar: { [weak self] in _ = self?.startCalendarEntry($0) },
                onClose: { [weak self] in self?.closeDrawer() }
            ))
            view.sizingOptions = []
            view.entered = { [weak self] in self?.closeWork?.cancel() }
            view.exited = { [weak self] in self?.scheduleClose() }
            panel.contentView = view
            drawer = panel
        }
        guard let drawer else { return }
        let wasVisible = drawer.isVisible
        if !presentation.isPresented {
            presentation.presentationID = UUID()
            presentation.actionError = nil
        }
        presentation.refreshClock()
        presentation.isPresented = true
        displayID = id
        let frame = EdgeDeadlineLayout.drawerFrame(in: screen.visibleFrame)
        if !wasVisible {
            drawer.alphaValue = 0
            drawer.setFrame(frame.offsetBy(dx: -8, dy: 0), display: false)
        } else { drawer.setFrame(frame, display: true) }
        // Hover must never take keyboard focus or activate Dashboard.
        drawer.orderFrontRegardless()
        if keyboard { drawer.makeKeyAndOrderFront(nil) }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : 0.18
            drawer.animator().setFrame(frame, display: true)
            drawer.animator().alphaValue = 1
        }
    }

    private func scheduleClose() {
        openWork?.cancel(); closeWork?.cancel()
        let current = generation
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.generation == current, self.presentation.isPresented,
                  self.drawer?.isKeyWindow != true else { return }
            let point = NSEvent.mouseLocation
            if self.drawer?.frame.contains(point) == true { return }
            if let id = self.displayID, self.handles[id]?.frame.contains(point) == true { return }
            self.closeDrawer()
        }
        closeWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.38, execute: work)
    }

    private func closeDrawer(animated: Bool = true) {
        openWork?.cancel(); closeWork?.cancel(); generation &+= 1
        presentation.isPresented = false
        guard let drawer else { return }
        guard animated, drawer.isVisible, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            drawer.orderOut(nil); drawer.alphaValue = 1
            return
        }
        let current = generation
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.14
            drawer.animator().alphaValue = 0
        } completionHandler: { [weak self, weak drawer] in
            DispatchQueue.main.async {
                guard let self, let drawer, self.generation == current else { return }
                drawer.orderOut(nil); drawer.alphaValue = 1
            }
        }
    }
}
