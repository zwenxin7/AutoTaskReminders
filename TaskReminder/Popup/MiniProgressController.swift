import SwiftUI
import AppKit
import QuartzCore

struct MiniProgressItem: Codable {
    var id: String
    var title: String
    var progress: Double
    var elapsedTime: TimeInterval
    var isPaused: Bool
    var estimatedMinutes: Int
    var notes: String
    var sessions: [ProgressSession]
    var type: MiniItemType
    var noteHistory: [ProgressSegment]? = nil
    var longTermAnchorID: UUID? = nil
    var reminderListIdentifier: String? = nil
    var focusTimer: FocusTimerState? = nil
    var scheduledWorkMinutes: Int? = nil
    var plannedBlockID: String? = nil
}

final class MiniProgressViewModel: ObservableObject {
    @Published var item: MiniProgressItem
    @Published var saveError: String?
    @Published var draftProgress: Double?
    @Published var draftNote = ""
    @Published var timerSettings = FocusTimerSettings()
    @Published var isCompact = false

    var hasDraft: Bool { draftProgress != nil || !draftNote.isEmpty }

    init(item: MiniProgressItem) {
        self.item = item
    }
}

/// Floating focus controls must join ordinary desktops and other apps' full-screen Spaces.
enum MiniProgressWindowPolicy {
    static let collectionBehavior: NSWindow.CollectionBehavior = [
        .canJoinAllSpaces, .canJoinAllApplications, .stationary, .fullScreenAuxiliary
    ]
}

struct MiniProgressLayout {
    static let expandedSize = NSSize(width: 340, height: 304)
    static let compactSize = NSSize(width: 310, height: 44)
    static let petIconSize = NSSize(width: 56, height: 56)
    static let petSelectorWidth: CGFloat = 300
    static let petSelectorRowHeight: CGFloat = 54
    static let screenMargin: CGFloat = 20
    /// Each icon on the pill's right: Small To-Dos basket, Dashboard, then +.
    static let companionIconWidth: CGFloat = 51
    static let dashboardButtonWidth: CGFloat = companionIconWidth * 3
    static let companionHeight: CGFloat = 56
    static let companionPetSize: CGFloat = 42
    static let companionInset: CGFloat = 10
    static let companionDivider: CGFloat = 1
    static let companionRingPadding: CGFloat = 7
    static let companionPanelSpacing: CGFloat = 8

    static func companionSize(timerWidth: CGFloat, above: NSSize = .zero) -> NSSize {
        let rowWidth = dashboardButtonWidth + (timerWidth > 0 ? timerWidth + companionDivider : 0)
        return NSSize(width: max(rowWidth, above.width) + 2 * companionInset,
                      height: companionHeight + 2 * companionInset
                          + (above.height > 0 ? above.height + companionPanelSpacing : 0))
    }

    static func petSelectorSize(taskCount: Int) -> NSSize {
        let count = min(max(taskCount, 1), 3)
        return NSSize(
            width: petSelectorWidth,
            height: 48 + CGFloat(count) * petSelectorRowHeight + 24
        )
    }

    /// Where floating panels may sit on `screen` without the Dock covering them.
    static func clearArea(on screen: NSScreen?) -> NSRect {
        guard let screen else { return NSRect(x: 0, y: 0, width: 1440, height: 900) }
        return DockSettings.current().clearArea(screenFrame: screen.frame, visibleFrame: screen.visibleFrame)
    }

    static func bottomRightFrame(in visibleFrame: NSRect, size: NSSize) -> NSRect {
        NSRect(
            x: visibleFrame.maxX - size.width - screenMargin,
            y: visibleFrame.minY + screenMargin,
            width: size.width,
            height: size.height
        )
    }

    // MARK: Moving the pill

    /// A press that moves less than this is still a click.
    static let pillDragThreshold: CGFloat = 4
    static let pillMoveKey = "desktopCompanionPillMove"
    /// Session details above the strip: the tallest thing that opens above the pill.
    static var tallestCompanionHeight: CGFloat {
        companionSize(timerWidth: compactSize.width, above: expandedSize).height
    }

    static func isPillDrag(from start: NSPoint, to point: NSPoint) -> Bool {
        hypot(point.x - start.x, point.y - start.y) >= pillDragThreshold
    }

    /// How far the pill may move from its usual spot: left by a tenth of the screen's width, and up
    /// by a quarter of the height above the Dock, while the tallest panel still fits below the menu bar.
    static func pillMoveLimit(clearArea: NSRect, screenFrame: NSRect) -> CGSize {
        let up = min(((screenFrame.maxY - clearArea.minY) / 4).rounded(.down),
                     clearArea.height - screenMargin - tallestCompanionHeight)
        return CGSize(width: (screenFrame.width / 10).rounded(.down), height: max(0, up))
    }

    /// `move.x` is points left of the usual spot, `move.y` points above it.
    static func clampedPillMove(_ move: CGPoint, limit: CGSize) -> CGPoint {
        CGPoint(x: min(max(move.x, 0), limit.width), y: min(max(move.y, 0), limit.height))
    }

    /// The clear area with its bottom-right corner moved, so everything placed from it follows the pill.
    static func movedArea(_ clearArea: NSRect, by move: CGPoint) -> NSRect {
        NSRect(x: clearArea.minX, y: clearArea.minY + move.y,
               width: clearArea.width - move.x, height: clearArea.height - move.y)
    }

    /// Where the pill and the panels above it are placed. The pill sits lower than other panels:
    /// its window drops the bottom screen margin, so only its own inset separates it from the Dock.
    static func pillArea(_ clearArea: NSRect, move: CGPoint) -> NSRect {
        var area = movedArea(clearArea, by: move)
        area.origin.y -= screenMargin
        area.size.height += screenMargin
        return area
    }

    static func savedPillMove(_ defaults: UserDefaults = .standard) -> CGPoint {
        guard let values = defaults.array(forKey: pillMoveKey) as? [Double], values.count == 2 else { return .zero }
        return CGPoint(x: max(0, values[0]), y: max(0, values[1]))
    }

    static func savePillMove(_ move: CGPoint, _ defaults: UserDefaults = .standard) {
        if move == .zero { defaults.removeObject(forKey: pillMoveKey) }
        else { defaults.set([Double(move.x), Double(move.y)], forKey: pillMoveKey) }
    }
}

enum MiniItemType: String, Codable { case task, habit }

struct ProgressSession: Codable {
    var startTime: Date
    var endTime: Date?
    var startProgress: Double
    var endProgress: Double?
    var note: String
}

struct MiniProgressRecoveryRecord: Codable, Identifiable {
    var id = UUID()
    var item: MiniProgressItem
    var endedAt: Date
    var reason: String
    var savedAt: Date? = nil
}

class MiniProgressController: NSObject, ObservableObject {
    static let shared = MiniProgressController()
    private let defaults: UserDefaults
    private let dailyPlan: DailyPlanManager
    private let workHistory: WorkHistoryStore
    private let recoveryKey = "miniProgressRecoveryRecords"
    private var applicationObserver: NSObjectProtocol?
    @Published private(set) var recoveryRecords: [MiniProgressRecoveryRecord] = []
    @Published private(set) var activeItems: [MiniProgressItem] = []
    /// How far the user dragged the pill from its usual spot: points left (x) and up (y).
    /// Saved once for every display and fitted to each one.
    @Published private(set) var pillMove: CGPoint = .zero

    init(defaults: UserDefaults = .standard, dailyPlan: DailyPlanManager = .shared, workHistory: WorkHistoryStore? = nil) {
        self.defaults = defaults
        self.dailyPlan = dailyPlan
        // Tests with their own defaults keep their work history there too.
        self.workHistory = workHistory ?? (defaults === UserDefaults.standard ? .shared : WorkHistoryStore(defaults: defaults))
        super.init()
        pillMove = MiniProgressLayout.savedPillMove(defaults)
        if let data = defaults.data(forKey: recoveryKey),
           let records = try? JSONDecoder().decode([MiniProgressRecoveryRecord].self, from: data) {
            recoveryRecords = records
        }
        applicationObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] _ in
            self?.recoverCollapsedBell()
        }
    }

    deinit {
        if let applicationObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(applicationObserver)
        }
        stopWatchingOutsideClicks()
    }

    private let stateKey = "miniProgressItems"
    private let startTimesKey = "miniProgressStartTimes"
    private var miniWindows: [String: NSPanel] = [:]
    private var miniItems: [String: MiniProgressItem] = [:]
    private var viewModels: [String: MiniProgressViewModel] = [:]
    private var timers: [String: Timer] = [:]
    private var startTimes: [String: Date] = [:]
    private var windowOrder: [String] = []
    private var visibleTaskID: String?
    private var petPanel: NSPanel?
    private let petViewModel = MiniProgressPetViewModel()
    private var openDashboard: ((NSScreen?) -> Void)?
    private var isSleeping = false
    private var isRestoringState = false
    private var replacingSessionID: String?
    private var notifiedTimerAlerts: [String: UUID] = [:]
    private var hoverWorkItem: DispatchWorkItem?
    private var pillDrag: (mouse: NSPoint, move: CGPoint, screen: NSScreen?)?
    private let pillDragArea = PillDragAreaOverlay()
    private var outsideClickMonitors: [Any] = []
    /// Replaceable so clicks made elsewhere on the Mac can't fold timers during tests.
    static var addGlobalClickMonitor: (NSEvent.EventTypeMask, @escaping (NSEvent) -> Void) -> Any? = {
        NSEvent.addGlobalMonitorForEvents(matching: $0, handler: $1)
    }
    /// Replaceable so tests use their own focus mode.
    var focusMode = FocusModeController.shared
    var taskSnapshot: () -> [TaskItem] = { [] }
    var startNextTask: (TaskItem) -> Bool = { _ in false }
    var onTimerAlert: () -> Void = {
        SoundManager.shared.play(.reminder)
        HapticFeedback.trigger()
    }

    private var timerPreferences: FocusTimerSettings {
        guard let data = defaults.data(forKey: "focusTimerSettings"),
              let value = try? JSONDecoder().decode(FocusTimerSettings.self, from: data) else {
            return FocusTimerSettings()
        }
        return value.normalized
    }
    private var presentationGeneration: UInt = 0
    private let maxWindows = 3
    
    /// Returns `true` only after the owning task/habit accepted its durable mutation. The mini
    /// window must not publish or persist a candidate state before that boundary succeeds.
    var onItemUpdated: ((String, MiniProgressItem) -> Bool)?
    var itemUpdateFailureMessage: ((String) -> String)?
    var onSessionReleased: (() -> Void)?
    /// Called when a session is finished for now, force ended or switched, after it closes.
    /// Pausing keeps the session open and does not call this.
    var onSessionEnded: ((MiniProgressItem) -> Void)?
    var onRecoverySaved: ((MiniProgressItem) -> Bool)?

    func startDesktopCompanion(onOpenDashboard: @escaping (NSScreen?) -> Void) {
        guard openDashboard == nil else { return }
        openDashboard = onOpenDashboard
        showPet(animated: false)
    }

    func stopDesktopCompanion() {
        openDashboard = nil
        presentationGeneration &+= 1
        hidePet()
    }

    private func openDashboardFromCompanion(on window: NSWindow?) {
        guard let openDashboard else { return }
        MainActor.assumeIsolated { PillPanels.closeAll() }
        let screen = window?.screen ?? activeScreen()
        hoverWorkItem?.cancel()
        petViewModel.isHoverVisible = false
        collapseAllToPet(animated: false)
        openDashboard(screen)
    }
    
    func show(
        title: String,
        id: String,
        progress: Double,
        estimatedMinutes: Int,
        type: MiniItemType,
        longTermAnchorID: UUID? = nil,
        reminderListIdentifier: String? = nil,
        scheduledWorkMinutes: Int? = nil,
        plannedBlockID: String? = nil
    ) -> Bool {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self] in
                _ = self?.show(title: title, id: id, progress: progress, estimatedMinutes: estimatedMinutes,
                               type: type, longTermAnchorID: longTermAnchorID,
                               reminderListIdentifier: reminderListIdentifier,
                               scheduledWorkMinutes: scheduledWorkMinutes, plannedBlockID: plannedBlockID)
            }
            return true
        }
        if miniWindows[id] != nil {
            guard plannedBlockID == nil || miniItems[id]?.plannedBlockID == plannedBlockID else { return false }
            if type == .task, miniItems[id]?.reminderListIdentifier != reminderListIdentifier {
                miniItems[id]?.reminderListIdentifier = reminderListIdentifier
                viewModels[id]?.item.reminderListIdentifier = reminderListIdentifier
                saveAllState()
            }
            if let longTermAnchorID {
                miniItems[id]?.longTermAnchorID = longTermAnchorID
                viewModels[id]?.item.longTermAnchorID = longTermAnchorID
                saveAllState()
            }
            if Thread.isMainThread {
                restoreTask(id: id)
            } else {
                DispatchQueue.main.async {
                    self.restoreTask(id: id)
                }
            }
            return true
        }
        guard miniWindows.count < maxWindows || replacingSessionID.map({ miniWindows[$0] != nil }) == true else { return false }
        var settings = type == .task && !isRestoringState
            ? (replacingSessionID.flatMap { miniItems[$0]?.focusTimer?.settings } ?? timerPreferences)
            : FocusTimerSettings()
        // A scheduled session's duration belongs to that block, not the next task.
        if let previousID = replacingSessionID, miniItems[previousID]?.scheduledWorkMinutes != nil {
            settings.workMinutes = timerPreferences.workMinutes
        }
        if type == .task, let scheduledWorkMinutes {
            settings.workMinutes = scheduledWorkMinutes
        }
        settings = settings.normalized
        if settings.mode == .pomodoro, !pauseOtherFocusTimers(except: id) { return false }
        var item = MiniProgressItem(
            id: id, title: title, progress: progress,
            elapsedTime: 0, isPaused: false,
            estimatedMinutes: estimatedMinutes, notes: "",
            sessions: [ProgressSession(startTime: Date(), endTime: nil, startProgress: progress, endProgress: nil, note: "")],
            type: type,
            longTermAnchorID: longTermAnchorID,
            reminderListIdentifier: reminderListIdentifier,
            scheduledWorkMinutes: type == .task ? scheduledWorkMinutes : nil,
            plannedBlockID: type == .task ? plannedBlockID : nil
        )
        if settings.mode == .pomodoro { item.focusTimer = FocusTimerState(settings: settings) }
        miniItems[id] = item
        if !isRestoringState { recordWork(item) }
        let viewModel = MiniProgressViewModel(item: item)
        viewModel.timerSettings = settings
        viewModels[id] = viewModel
        startTimes[id] = Date()
        let view = MiniProgressView(
            model: viewModel,
            onUpdateProgress: { [weak self] p in
                self?.setProgress(id: id, progress: p) ?? false
            },
            onPauseResume: { [weak self] in
                self?.togglePause(id: id) ?? false
            },
            onFinishSession: { [weak self] progress in
                self?.finishSession(id: id, progress: progress) ?? false
            },
            onForceEnd: { [weak self] progress, note in
                self?.confirmForceEnd(id: id, progress: progress, note: note) ?? false
            },
            onAddNote: { [weak self] note, progress in
                self?.addNote(id: id, note: note, progress: progress) ?? false
            },
            onCollapseRequested: { [weak self] in
                self?.collapseTask(id: id)
            },
            onExpandRequested: { [weak self] in self?.restoreTask(id: id) },
            onTimerSettings: { [weak self] settings in
                self?.configureTimer(id: id, settings: settings) ?? false
            },
            onTimerAction: { [weak self] action in
                self?.performTimerAction(id: id, action: action) ?? false
            },
            nextTasks: { [weak self] in self?.nextFocusTasks(excluding: id) ?? [] },
            onNextTask: { [weak self] taskID in
                self?.switchFocusTask(from: id, to: taskID) ?? false
            },
            onOpenDashboard: openDashboard == nil ? nil : { [weak self] in
                self?.openDashboardFromCompanion(on: self?.miniWindows[id])
            },
            onFocusMode: { [weak self] in self?.enterFocusMode(id: id) }
        )
        let hosting = FirstClickHostingView(rootView: view)
        hosting.sizingOptions = []
        let size = progressSize(compact: false)
        hosting.frame = NSRect(origin: .zero, size: size)
        let panel = InteractivePanel(contentRect: NSRect(origin: .zero, size: size),
                            styleMask: [.borderless, .fullSizeContentView, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = MiniProgressWindowPolicy.collectionBehavior
        panel.titlebarAppearsTransparent = true
        panel.titleVisibility = .hidden
        panel.isMovableByWindowBackground = openDashboard == nil
        makePillDraggable(panel)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        if openDashboard != nil { panel.hasShadow = false }
        panel.contentView = hosting
        panel.isReleasedWhenClosed = false
        panel.setFrame(expandedFrame(), display: false)
        miniWindows[id] = panel
        windowOrder.append(id)
        if isRestoringState {
            panel.orderOut(nil)
        } else {
            restoreTask(id: id)
        }
        let timer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            self?.updateTimer(id: id)
        }
        RunLoop.main.add(timer, forMode: .common)
        timers[id] = timer
        refreshPetState()
        if !isRestoringState, replacingSessionID == nil { saveAllState() }
        return true
    }
    
    func updateProgress(for id: String, progress: Double) {
        setProgress(id: id, progress: progress)
    }
    
    func closeWindow(id: String) {
        focusMode.sessionEnded(id: id)
        if let item = miniItems[id] { recordWork(item, working: false, isOpen: false) }
        let wasVisible = visibleTaskID == id
        timers[id]?.invalidate(); timers.removeValue(forKey: id)
        miniWindows[id]?.close(); miniWindows.removeValue(forKey: id)
        miniItems.removeValue(forKey: id); viewModels.removeValue(forKey: id); startTimes.removeValue(forKey: id)
        notifiedTimerAlerts.removeValue(forKey: id)
        windowOrder.removeAll { $0 == id }
        if wasVisible { visibleTaskID = nil }
        refreshPetState()
        if miniItems.isEmpty, openDashboard == nil {
            hidePet()
        } else if miniItems.isEmpty || wasVisible || petPanel?.isVisible == true {
            showPet(animated: true)
        }
        saveAllState()
    }
    
    func closeAll() {
        for id in Array(miniWindows.keys) { closeWindow(id: id) }
        if openDashboard == nil { hidePet() }
    }
    
    func hasMiniWindow(for id: String) -> Bool { miniWindows[id] != nil }

    /// Shows a session's timer full screen on the pill's display. With no `id`, the session that was
    /// just started or opened. The pill and its panels stay as they are, ready for when focus mode ends.
    func enterFocusMode(id requested: String? = nil) {
        guard let id = requested ?? visibleTaskID ?? windowOrder.last, let model = viewModels[id] else { return }
        let screen = miniWindows[id]?.screen ?? petPanel?.screen
        focusMode.open(id: id, model: model, actions: FocusModeActions(
            pauseResume: { [weak self] in self?.togglePause(id: id) ?? false },
            timerAction: { [weak self] action in self?.performTimerAction(id: id, action: action) ?? false },
            openDetails: { [weak self] in self?.restoreTask(id: id) }
        ), on: screen ?? activeScreen())
    }
    
    func hasActiveTaskWindow() -> Bool {
        miniItems.values.contains { $0.type == .task && !$0.isPaused }
    }
    
    /// Tasks whose timers are running, in the order they were opened.
    var runningTasks: [MiniProgressItem] { activeItems.filter { $0.type == .task && !$0.isPaused } }

    func activeItem(for id: String) -> MiniProgressItem? { miniItems[id] }

    /// The visible companion or open timer, so other panels can stay clear of it.
    var visibleCompanionFrame: NSRect? {
        let panels = [petPanel, visibleTaskID.flatMap { miniWindows[$0] }].compactMap { $0 }.filter(\.isVisible)
        guard let first = panels.first else { return nil }
        return panels.dropFirst().reduce(first.frame) { $0.union($1.frame) }
    }
    func viewModelForTesting(id: String) -> MiniProgressViewModel? { viewModels[id] }

    @discardableResult
    func configureTimer(id: String, settings: FocusTimerSettings, at now: Date = Date()) -> Bool {
        guard let current = miniItems[id], current.type == .task else { return false }
        let settings = settings.normalized
        let timerMatches = settings.mode == .simple
            ? current.focusTimer == nil
            : current.focusTimer?.settings == settings
        if viewModels[id]?.timerSettings == settings, timerMatches { return true }
        if settings.mode == .pomodoro, !current.isPaused, !pauseOtherFocusTimers(except: id) { return false }
        var item = checkpoint(current, at: now)
        if settings.mode == .simple {
            item.focusTimer = nil
        } else if item.focusTimer != nil {
            // The active phase keeps its duration; these settings apply next phase.
            item.focusTimer?.settings = settings
        } else {
            item.focusTimer = FocusTimerState(settings: settings, at: now)
        }
        guard accept(item, id: id) else { return false }
        viewModels[id]?.timerSettings = settings
        startTimes[id] = Self.resumedStartDate(elapsedTime: item.elapsedTime, now: now)
        var preferences = settings
        if item.scheduledWorkMinutes != nil { preferences.workMinutes = timerPreferences.workMinutes }
        if let data = try? JSONEncoder().encode(preferences) { defaults.set(data, forKey: "focusTimerSettings") }
        saveAllState()
        return true
    }

    private func pauseOtherFocusTimers(except id: String) -> Bool {
        for other in Array(miniItems.values) where other.id != id && other.focusTimer != nil && !other.isPaused {
            guard togglePause(id: other.id) else {
                viewModels[id]?.saveError = "Pause the other focus session before starting this one."
                return false
            }
        }
        return true
    }

    @discardableResult
    func performTimerAction(id: String, action: FocusTimerAction, at now: Date = Date()) -> Bool {
        guard let current = miniItems[id], current.focusTimer != nil else { return false }
        if case .keepWorking = action {
            var settings = current.focusTimer!.settings
            settings.mode = .simple
            return configureTimer(id: id, settings: settings, at: now)
        }
        var item = checkpoint(current, at: now)
        switch action {
        case .startBreak:
            guard item.focusTimer?.phase == .workComplete else { return false }
            if !pauseOtherFocusTimers(except: id) { return false }
            item.focusTimer?.startBreak(at: now)
        case .continueBreak(let minutes):
            guard item.focusTimer?.continueBreak(minutes: minutes, at: now) == true,
                  pauseOtherFocusTimers(except: id) else { return false }
        case .continueTask:
            guard item.focusTimer?.phase.isRunning == false else { return false }
            if !pauseOtherFocusTimers(except: id) { return false }
            item.focusTimer?.startWork(at: now)
            if item.sessions.last?.endTime != nil {
                item.sessions.append(ProgressSession(startTime: now, startProgress: item.progress, note: ""))
            }
        case .skipBreak:
            guard item.focusTimer?.phase == .rest else { return false }
            item.focusTimer?.skipBreak(at: now)
        case .keepWorking: break
        }
        item.isPaused = false
        guard accept(item, id: id) else { return false }
        startTimes[id] = Self.resumedStartDate(elapsedTime: item.elapsedTime, now: now)
        announceTimerIfNeeded(item)
        saveAllState()
        return true
    }

    /// Today's planned sessions come first, then the usual ranking.
    func nextFocusTasks(excluding id: String, at now: Date = Date()) -> [TaskItem] {
        let excluded = Set(miniItems.keys).union([id])
        let tasks = taskSnapshot()
        let ranked = TaskRanker.shared.focusCandidates(tasks, excluding: excluded, at: now)
        let planned = MomentumRules.todaysPlanned(
            PlanSessionReader.sessions(blocks: DailyPlanManager.shared.plannedCalendarBlocks, anchors: [], now: now),
            now: now, calendar: .autoupdatingCurrent)
        let open = TaskHierarchyRules.grouped(tasks).flatMap { [$0] + $0.steps }.filter { !$0.isCompleted }
        return MomentumRules.orderedNextTasks(ranked, planned: planned, open: open, excluding: excluded)
    }

    /// Save the old session first, and keep its window/draft available if either save or start fails.
    @discardableResult
    func switchFocusTask(from id: String, to nextID: String) -> Bool {
        guard var item = miniItems[id], let model = viewModels[id],
              item.focusTimer?.shouldChooseNextTask == true,
              let next = nextFocusTasks(excluding: id).first(where: { $0.id == nextID }) else {
            viewModels[id]?.saveError = "This task is no longer available. Refresh and choose another."
            return false
        }
        item = checkpoint(item, at: Date())
        item = Self.itemByAddingNote(item, note: model.draftNote, progress: model.draftProgress)
        item = Self.itemByFinishingSession(item, progress: model.draftProgress ?? item.progress)
        item.isPaused = true
        guard accept(item, id: id) else { return false }
        model.draftNote = ""
        model.draftProgress = nil
        saveAllState()
        replacingSessionID = id
        defer { replacingSessionID = nil }
        guard startNextTask(next) else {
            model.saveError = "Could not start the next task. Your previous task and notes are saved; retry or continue it."
            return false
        }
        guard miniItems[next.id] != nil else {
            model.saveError = "The next timer could not be opened. Your current session is kept."
            return false
        }
        releasePlannedBlock(for: item)
        closeWindow(id: id)
        onSessionEnded?(item)
        return true
    }

    private func checkpoint(_ original: MiniProgressItem, at now: Date) -> MiniProgressItem {
        var item = original
        if var timer = item.focusTimer {
            item.elapsedTime += timer.advance(to: now, paused: item.isPaused)
            item.focusTimer = timer
        } else if !item.isPaused, let start = startTimes[item.id] {
            item.elapsedTime = max(item.elapsedTime, now.timeIntervalSince(start))
        }
        return item
    }

    private func announceTimerIfNeeded(_ item: MiniProgressItem) {
        guard let alertID = item.focusTimer?.alertID, notifiedTimerAlerts[item.id] != alertID else { return }
        notifiedTimerAlerts[item.id] = alertID
        onTimerAlert()
    }

    func updateListAssociations(from tasks: [TaskItem]) {
        let byID = Dictionary(uniqueKeysWithValues: tasks.map { ($0.id, $0.reminderListIdentifier) })
        var changed = false
        for id in Array(miniItems.keys) where miniItems[id]?.type == .task {
            guard let listID = byID[id], miniItems[id]?.reminderListIdentifier != listID else { continue }
            miniItems[id]?.reminderListIdentifier = listID
            viewModels[id]?.item.reminderListIdentifier = listID
            changed = true
        }
        if changed {
            refreshPetState()
            saveAllState()
        }
    }

    func clearListAssociation(id: String) {
        guard miniItems[id]?.reminderListIdentifier != nil else { return }
        miniItems[id]?.reminderListIdentifier = nil
        viewModels[id]?.item.reminderListIdentifier = nil
        refreshPetState()
        saveAllState()
    }

    var petStateForTesting: MiniProgressPetState { petViewModel.state }
    var petPanelCountForTesting: Int { petPanel == nil ? 0 : 1 }
    var isPetVisibleForTesting: Bool { petPanel?.isVisible == true }
    var isPetSelectorVisibleForTesting: Bool { petViewModel.isSelectorVisible }
    var visibleTaskIDForTesting: String? { visibleTaskID }
    var isWatchingOutsideClicksForTesting: Bool { !outsideClickMonitors.isEmpty }
    var activeTimerCountForTesting: Int { timers.count }
    var petHidesOnDeactivateForTesting: Bool? { petPanel?.hidesOnDeactivate }
    func taskPanelHidesOnDeactivateForTesting(id: String) -> Bool? {
        miniWindows[id]?.hidesOnDeactivate
    }

    func prepareForSleep() {
        FloatingPanelPresence.note("sleep: pill waits for wake")
        isSleeping = true
        checkpointElapsedTimes()
        workHistory.stopAll()
        collapseAllToPet(animated: false)
        timers.values.forEach { $0.invalidate() }
        timers.removeAll()
        saveAllState()
    }

    func resumeAfterWake(at now: Date = Date()) {
        isSleeping = false
        for (id, original) in miniItems {
            var item = original
            if item.focusTimer != nil {
                item.focusTimer?.recover(at: now, wasPaused: item.isPaused)
                item.isPaused = item.isPaused || item.focusTimer?.phase.isRunning == true
                miniItems[id] = item
                publish(item, id: id)
                if let alert = item.focusTimer?.alertID { notifiedTimerAlerts[id] = alert }
            }
            if !item.isPaused {
                startTimes[id] = Self.resumedStartDate(elapsedTime: item.elapsedTime, now: now)
            }
            recordWork(item, at: now)
            guard miniWindows[id] != nil, timers[id] == nil else { continue }
            timers[id] = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
                self?.updateTimer(id: id)
            }
            if let timer = timers[id] {
                RunLoop.main.add(timer, forMode: .common)
            }
        }
        // Sleep can leave this long-lived window off full-screen Spaces. A new one, like a
        // relaunch gives, joins them all again.
        if petPanel != nil { replacePetPanel(event: "wake") }
        collapseAllToPet(animated: false)
    }

    static func resumedStartDate(elapsedTime: TimeInterval, now: Date) -> Date {
        now.addingTimeInterval(-max(0, elapsedTime))
    }
    
    @discardableResult
    func togglePause(id: String) -> Bool {
        guard let current = miniItems[id] else { return false }
        let now = Date()
        var item = checkpoint(current, at: now)
        if item.isPaused, item.focusTimer != nil, !pauseOtherFocusTimers(except: id) { return false }
        item.isPaused.toggle()
        guard accept(item, id: id) else { return false }
        startTimes[id] = Self.resumedStartDate(elapsedTime: item.elapsedTime, now: now)
        announceTimerIfNeeded(item)
        saveAllState()
        if item.isPaused { onSessionReleased?() }
        return true
    }

    @discardableResult
    private func addNote(id: String, note: String, progress: Double) -> Bool {
        guard let currentItem = miniItems[id] else { return false }
        let item = Self.itemByAddingNote(currentItem, note: note, progress: progress)
        guard item.notes != currentItem.notes || item.noteHistory != currentItem.noteHistory else {
            return true
        }
        guard accept(item, id: id) else { return false }
        saveAllState()
        return true
    }

    @discardableResult
    func finishSession(id: String, progress: Double) -> Bool {
        guard var item = miniItems[id] else { return false }
        item = checkpoint(item, at: Date())
        item = Self.itemByFinishingSession(item, progress: progress)
        guard accept(item, id: id) else { return false }
        releasePlannedBlock(for: item)
        closeWindow(id: id)
        onSessionEnded?(item)
        onSessionReleased?()
        return true
    }
    
    func updateTimer(id: String, at now: Date = Date()) {
        guard let current = miniItems[id], !current.isPaused else { return }
        let item = checkpoint(current, at: now)
        miniItems[id] = item
        publish(item, id: id)
        workHistory.heartbeat(at: now)
        announceTimerIfNeeded(item)
        if item.focusTimer?.phase != current.focusTimer?.phase { saveAllState() }
    }

    @discardableResult
    private func setProgress(id: String, progress: Double) -> Bool {
        guard let current = miniItems[id] else { return false }
        var item = checkpoint(current, at: Date())
        item = Self.itemByUpdatingProgress(item, progress: progress)
        guard accept(item, id: id) else { return false }
        if item.progress >= 1 {
            closeWindow(id: id)
            return true
        }
        saveAllState()
        return true
    }

    @discardableResult
    private func accept(_ candidate: MiniProgressItem, id: String) -> Bool {
        guard Self.isDurablyAccepted(id: id, item: candidate, by: onItemUpdated) else {
            viewModels[id]?.saveError = itemUpdateFailureMessage?(id)
                ?? "The task or session could not be saved. Retry, or force end this session to keep a local recovery record."
            return false
        }
        viewModels[id]?.saveError = nil
        miniItems[id] = candidate
        publish(candidate, id: id)
        return true
    }

    /// Kept internal so the failure boundary can be regression-tested without constructing AppKit
    /// windows. A missing callback is accepted during the short launch interval before callbacks
    /// are installed; lifecycle prevents presentation during that interval.
    static func isDurablyAccepted(
        id: String,
        item: MiniProgressItem,
        by acceptor: ((String, MiniProgressItem) -> Bool)?
    ) -> Bool {
        acceptor?(id, item) ?? true
    }

    private func collapseTask(id: String) {
        guard visibleTaskID == id, let model = viewModels[id] else { return }
        if model.isCompact { collapseAllToPet() }
        else { showTask(id: id, compact: true) }
    }
    
    /// Replaces every visible progress panel with one passive companion. Task windows remain alive
    /// and their timers continue to run; only their AppKit presentation changes.
    func collapseAllToPet(animated: Bool = true) {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self] in
                self?.collapseAllToPet(animated: animated)
            }
            return
        }
        guard !miniItems.isEmpty else {
            if openDashboard != nil {
                showPet(animated: false)
                recoverCollapsedBell()
            } else {
                hidePet()
            }
            return
        }
        presentationGeneration &+= 1
        let generation = presentationGeneration
        let destination = petFrame(selectorVisible: false)
        let visiblePanels = windowOrder.compactMap { id -> (String, NSPanel)? in
            guard let panel = miniWindows[id], panel.isVisible else { return nil }
            return (id, panel)
        }
        visibleTaskID = nil
        refreshPetState()
        showPet(animated: animated)

        for (index, entry) in visiblePanels.enumerated() {
            let (id, panel) = entry
            guard animated else {
                panel.orderOut(nil)
                panel.alphaValue = 1
                panel.setFrame(expandedFrame(), display: false)
                continue
            }
            let reduceMotion = accessibilityReduceMotion
            let delay = reduceMotion ? 0 : 0.025 * Double(index)
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self, weak panel] in
                // A click, sleep, or Space change may have superseded this queued collapse.
                guard let self, let panel, self.presentationGeneration == generation,
                      self.miniWindows[id] === panel else { return }
                NSAnimationContext.runAnimationGroup { context in
                    context.duration = self.animationDuration(0.18, animated: animated)
                    context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                    if !reduceMotion {
                        panel.animator().setFrame(destination, display: true)
                    }
                    panel.animator().alphaValue = 0
                } completionHandler: { [weak self, weak panel] in
                    guard let self, let panel else { return }
                    DispatchQueue.main.async {
                        guard self.presentationGeneration == generation else { return }
                        panel.orderOut(nil)
                        panel.alphaValue = 1
                        panel.setFrame(self.expandedFrame(), display: false)
                    }
                }
            }
        }
        // A later application-deactivation collapse supersedes Space recovery too;
        // the new presentation must own its own retries instead of only cancelling them.
        recoverCollapsedBell()
    }

    /// The open timer or session picker. The ring alone has nothing to collapse.
    private var openPanel: NSPanel? {
        if let visibleTaskID { return miniWindows[visibleTaskID] }
        return petViewModel.isSelectorVisible ? petPanel : nil
    }

    // MARK: Add window

    /// Only one panel opens above the pill. Session details fold to the strip, keeping drafts.
    func prepareForAddWindow() {
        hoverWorkItem?.cancel()
        petViewModel.isHoverVisible = false
        if petViewModel.isSelectorVisible { hidePetSelector() }
        if let id = visibleTaskID, viewModels[id]?.isCompact == false { showTask(id: id, compact: true) }
        if visibleTaskID == nil, petPanel?.isVisible == true { petPanel?.setFrame(petFrame(selectorVisible: false), display: true) }
    }

    /// Where the companion and everything above it is placed: clear of the Dock, moved with the pill.
    func companionArea() -> NSRect {
        let screen = activeScreen()
        let clear = MiniProgressLayout.clearArea(on: screen)
        guard openDashboard != nil, let screen else { return clear }
        return MiniProgressLayout.pillArea(clear, move: fittedPillMove(clear: clear, screen: screen))
    }

    private func fittedPillMove(clear: NSRect, screen: NSScreen) -> CGPoint {
        MiniProgressLayout.clampedPillMove(pillMove, limit: MiniProgressLayout.pillMoveLimit(clearArea: clear, screenFrame: screen.frame))
    }

    func ownsCompanionWindow(_ window: NSWindow?) -> Bool {
        guard let window else { return false }
        return window === petPanel || miniWindows.values.contains { $0 === window }
    }

    private func closePillPanels() {
        if Thread.isMainThread { MainActor.assumeIsolated { PillPanels.closeAll() } }
    }

    /// Watches clicks only while something is open. Both monitors observe without consuming, so
    /// the click still reaches whatever the user clicked.
    private func watchOutsideClicks() {
        guard outsideClickMonitors.isEmpty else { return }
        let clicks: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        // The global monitor sees only other apps' clicks; the local one sees only ours.
        let global = Self.addGlobalClickMonitor(clicks) { [weak self] event in
            self?.handleClick(in: nil, clickCount: event.clickCount)
        }
        let local = NSEvent.addLocalMonitorForEvents(matching: clicks) { [weak self] event in
            self?.handleClick(in: event.window, clickCount: event.clickCount)
            return event
        }
        outsideClickMonitors = [global, local].compactMap { $0 }
    }

    private func stopWatchingOutsideClicks() {
        outsideClickMonitors.forEach(NSEvent.removeMonitor)
        outsideClickMonitors = []
    }

    /// Folds the open timer or picker when a click lands outside it. `window` is nil for clicks in
    /// other apps. Timers and drafts are kept, as with the collapse button.
    func handleClick(in window: NSWindow?, clickCount: Int = 1) {
        guard let openPanel else {
            stopWatchingOutsideClicks()
            return
        }
        // The second click of a double-click on Start must not fold the timer it just opened,
        // and a confirmation belongs to the session that asked for it.
        guard clickCount <= 1, NSApp.modalWindow == nil else { return }
        // Input-method candidates belong to another process; choosing one is still typing here.
        if (openPanel.firstResponder as? NSTextView)?.hasMarkedText() == true { return }
        // Focus mode shows this same timer; clicking it leaves the pill as it was.
        if focusMode.owns(window) { return }
        // Typing above the pill must not fold the timer below it.
        if MainActor.assumeIsolated({ PillPanels.owns(window) }) { return }
        // Popovers opened from the panel are its child windows.
        var clicked = window
        while let current = clicked {
            if current === openPanel { return }
            clicked = current.parent
        }
        if visibleTaskID == nil { hidePetSelector() } else { collapseAllToPet() }
        stopWatchingOutsideClicks()
    }

    /// Opens the shared selector only in response to a user click. Showing the passive pet itself
    /// never activates TaskReminder or steals focus from the user's current app.
    func showPetSelector() {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self] in self?.showPetSelector() }
            return
        }
        hoverWorkItem?.cancel()
        petViewModel.isHoverVisible = false
        closePillPanels()
        if let alert = activeItems.first(where: { $0.focusTimer?.alertID != nil }) {
            restoreTask(id: alert.id)
            return
        }
        if activeItems.count == 1, let item = activeItems.first {
            showTask(id: item.id, compact: true)
            return
        }
        guard !miniItems.isEmpty else { return }
        presentationGeneration &+= 1
        visibleTaskID = nil
        miniWindows.values.forEach { $0.orderOut(nil) }
        ensurePetPanel()
        refreshPetState()
        withAnimation(accessibilityReduceMotion ? .linear(duration: 0.1) : .easeOut(duration: 0.18)) {
            petViewModel.isSelectorVisible = true
        }
        watchOutsideClicks()
        guard let petPanel else { return }
        let target = petFrame(selectorVisible: true)
        WindowPresenter.bringToFront(petPanel, level: .floating)
        if accessibilityReduceMotion {
            petPanel.setFrame(target, display: true)
            petPanel.alphaValue = 1
            return
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = animationDuration(0.18, animated: true)
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            petPanel.animator().setFrame(target, display: true)
            petPanel.animator().alphaValue = 1
        }
    }

    func restoreTask(id: String) {
        showTask(id: id, compact: false)
    }

    private func showTask(id: String, compact: Bool) {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self] in self?.showTask(id: id, compact: compact) }
            return
        }
        guard var panel = miniWindows[id], let model = viewModels[id] else { return }
        if !compact { closePillPanels() }
        watchOutsideClicks()
        let size = progressSize(compact: compact)
        if visibleTaskID == id, panel.isVisible, panel.alphaValue == 1 {
            let frame = panel.frame
            let target = NSRect(x: frame.maxX - size.width, y: frame.minY, width: size.width, height: size.height)
            if model.isCompact != compact || frame.size != size {
                model.isCompact = compact
                NSAnimationContext.runAnimationGroup { context in
                    context.duration = accessibilityReduceMotion ? 0 : 0.18
                    context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                    panel.animator().setFrame(target, display: true)
                }
            }
            if !compact { WindowPresenter.bringToFront(panel, level: .floating) }
            return
        }

        hoverWorkItem?.cancel()
        petViewModel.isHoverVisible = false
        presentationGeneration &+= 1
        visibleTaskID = id
        miniWindows.forEach { otherID, otherPanel in
            if otherID != id { otherPanel.orderOut(nil) }
        }
        let source = petPanel?.frame ?? petFrame(selectorVisible: false)
        hidePet()
        model.isCompact = compact
        let target = progressFrame(size: size)
        panel.hidesOnDeactivate = false
        panel.alphaValue = 0
        panel.setFrame(accessibilityReduceMotion ? target : source, display: false)
        if compact { panel.orderFrontRegardless() }
        else { WindowPresenter.bringToFront(panel, level: .floating) }
        if !FloatingPanelPresence.isOnActiveSpace(panel) {
            // A session window kept for hours can be left off a full-screen Space; move it to a new one.
            panel = FloatingPanelPresence.replacement(for: panel)
            miniWindows[id] = panel
            if compact { panel.orderFrontRegardless() }
            else { WindowPresenter.bringToFront(panel, level: .floating) }
            FloatingPanelPresence.record("open timer", panel, name: "timer", rebuilt: true)
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = animationDuration(0.24, animated: true)
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().setFrame(target, display: true)
            panel.animator().alphaValue = 1
        }
    }

    func handleActiveSpaceChange() {
        hoverWorkItem?.cancel()
        petViewModel.isHoverVisible = false
        // AppKit is already animating the Space transition. A second window animation
        // can leave the panel ordered behind the destination Space.
        collapseAllToPet(animated: false)
        // After the last recovery retry: record what the user is looking at, and replace a pill
        // macOS left off this Space.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
            self?.checkPetPresence(event: "space change")
        }
    }

    /// The Dock moved or resized, or a display changed: keep the resting pill clear of the Dock.
    func handleScreenChange() {
        guard canRecoverCompanion, let panel = petPanel, panel.isVisible else { return }
        let target = petFrame(selectorVisible: false)
        if panel.frame != target { panel.setFrame(target, display: true) }
    }

    private func recoverCollapsedBell() {
        guard canRecoverCompanion else { return }
        let generation = presentationGeneration
        // App activation can hide the bell without a Space change. Window ordering may
        // also finish after either notification; restore only the passive presentation.
        let delays = [0.0, 0.15, 0.5, 1.0]
        for delay in delays {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let self, self.presentationGeneration == generation,
                      self.canRecoverCompanion,
                      let panel = self.petPanel else { return }
                panel.setFrame(self.petFrame(selectorVisible: false), display: true)
                panel.alphaValue = 1
                let present = FloatingPanelPresence.reassert(panel)
                if delay == delays.last, !present { self.replacePetPanel(event: "app switch") }
            }
        }
    }

    /// Records the pill's state, or why TaskReminder is keeping it hidden, and replaces it
    /// when it should show but isn't on this Space.
    private func checkPetPresence(event: String) {
        guard canRecoverCompanion, let panel = petPanel else {
            FloatingPanelPresence.note("\(event) pill: kept hidden: \(companionHiddenReason)")
            return
        }
        guard FloatingPanelPresence.reassert(panel) else {
            replacePetPanel(event: event)
            return
        }
        FloatingPanelPresence.record(event, panel, name: "pill")
    }

    private func replacePetPanel(event: String) {
        guard let old = petPanel else { return }
        let panel = FloatingPanelPresence.replacement(for: old)
        petPanel = panel
        if canRecoverCompanion {
            panel.setFrame(petFrame(selectorVisible: false), display: true)
            panel.alphaValue = 1
            FloatingPanelPresence.reassert(panel)
        }
        FloatingPanelPresence.record(event, panel, name: "pill", rebuilt: true)
    }

    private var companionHiddenReason: String {
        if isSleeping { return "waiting for wake" }
        if visibleTaskID != nil { return "timer open" }
        if petViewModel.isSelectorVisible { return "session picker open" }
        if petPanel == nil { return "no pill yet" }
        return miniItems.isEmpty ? "no desktop companion" : "sessions without timers"
    }

    private var canRecoverCompanion: Bool {
        guard !isSleeping, visibleTaskID == nil, !petViewModel.isSelectorVisible else { return false }
        return miniItems.isEmpty ? openDashboard != nil : !timers.isEmpty
    }

    private func showPet(animated: Bool) {
        if miniItems.isEmpty {
            hoverWorkItem?.cancel()
            petViewModel.isHoverVisible = false
            if isSleeping { return }
        }
        ensurePetPanel()
        refreshPetState()
        withAnimation(accessibilityReduceMotion ? .linear(duration: 0.1) : .easeInOut(duration: 0.18)) {
            petViewModel.isSelectorVisible = false
        }
        guard let petPanel else { return }
        let wasVisible = petPanel.isVisible
        petPanel.setFrame(petFrame(selectorVisible: false), display: true)
        petPanel.alphaValue = 1
        petPanel.orderFrontRegardless()
        if animated || !wasVisible {
            petViewModel.announceAppearance()
        }
    }

    private func hidePetSelector() {
        guard let petPanel, !miniItems.isEmpty else { return }
        withAnimation(accessibilityReduceMotion ? .linear(duration: 0.1) : .easeInOut(duration: 0.18)) {
            petViewModel.isSelectorVisible = false
        }
        if accessibilityReduceMotion {
            petPanel.setFrame(petFrame(selectorVisible: false), display: true)
            return
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = animationDuration(0.18, animated: true)
            context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            petPanel.animator().setFrame(petFrame(selectorVisible: false), display: true)
        }
    }

    private func setPetHover(_ hovering: Bool) {
        hoverWorkItem?.cancel()
        guard !miniItems.isEmpty, !petViewModel.isSelectorVisible,
              !MainActor.assumeIsolated({ PillPanels.isAnyOpen }) else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.petPanel?.isVisible == true, self.visibleTaskID == nil,
                  !self.miniItems.isEmpty, !self.petViewModel.isSelectorVisible else { return }
            self.petViewModel.isHoverVisible = hovering
            self.petPanel?.setFrame(self.petFrame(selectorVisible: false), display: true)
        }
        hoverWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + (hovering ? 0.3 : 0.18), execute: work)
    }

    private func hidePet() {
        hoverWorkItem?.cancel()
        petViewModel.isHoverVisible = false
        petViewModel.isSelectorVisible = false
        petPanel?.orderOut(nil)
    }

    private func ensurePetPanel() {
        guard petPanel == nil else { return }
        let view = MiniProgressPetView(
            model: petViewModel,
            onShowSelector: { [weak self] in self?.showPetSelector() },
            onHideSelector: { [weak self] in self?.hidePetSelector() },
            onSelectTask: { [weak self] id in self?.restoreTask(id: id) },
            onHoverChanged: { [weak self] hovering in self?.setPetHover(hovering) },
            onOpenDashboard: openDashboard == nil ? nil : { [weak self] in
                self?.openDashboardFromCompanion(on: self?.petPanel)
            }
        )
        let hosting = FirstClickHostingView(rootView: view)
        let frame = petFrame(selectorVisible: false)
        hosting.frame = NSRect(origin: .zero, size: frame.size)
        let panel = InteractivePanel(
            contentRect: frame,
            styleMask: [.borderless, .fullSizeContentView, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = MiniProgressWindowPolicy.collectionBehavior
        panel.isReleasedWhenClosed = false
        panel.isMovableByWindowBackground = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        makePillDraggable(panel)
        panel.contentView = hosting
        petPanel = panel
    }

    private func refreshPetState() {
        let knownIDs = Set(windowOrder)
        let missingIDs = miniItems.keys.filter { !knownIDs.contains($0) }.sorted()
        let orderedIDs = windowOrder + missingIDs
        activeItems = orderedIDs.compactMap { miniItems[$0] }
        petViewModel.state = MiniProgressPetState(items: activeItems)
    }

    private func activeScreen() -> NSScreen? {
        // A drag stays on the display it started on, even if the pointer crosses to another.
        if let pillDrag { return pillDrag.screen }
        let mouseLocation = NSEvent.mouseLocation
        return NSScreen.screens.first { NSMouseInRect(mouseLocation, $0.frame, false) }
            ?? NSScreen.main
            ?? NSScreen.screens.first
    }

    private func expandedFrame() -> NSRect {
        progressFrame(size: progressSize(compact: false))
    }

    private func progressSize(compact: Bool) -> NSSize {
        if openDashboard == nil {
            return compact ? MiniProgressLayout.compactSize : MiniProgressLayout.expandedSize
        }
        return MiniProgressLayout.companionSize(timerWidth: MiniProgressLayout.compactSize.width,
                                               above: compact ? .zero : MiniProgressLayout.expandedSize)
    }

    private func progressFrame(size: NSSize) -> NSRect {
        let visibleFrame = companionArea()
        return MiniProgressLayout.bottomRightFrame(
            in: visibleFrame,
            size: size
        )
    }

    private func petFrame(selectorVisible: Bool) -> NSRect {
        let visibleFrame = companionArea()
        let selectorSize = MiniProgressLayout.petSelectorSize(taskCount: miniItems.count)
        let hoverSize = NSSize(width: 280, height: 96 + CGFloat(miniItems.count) * 60)
        let size: NSSize
        if openDashboard != nil {
            let ringWidth = MiniProgressLayout.companionPetSize + 2 * MiniProgressLayout.companionRingPadding
            let hoverSummarySize = NSSize(width: 280, height: 20 + CGFloat(miniItems.count) * 54)
            let above = selectorVisible ? selectorSize : (petViewModel.isHoverVisible ? hoverSummarySize : .zero)
            size = MiniProgressLayout.companionSize(timerWidth: miniItems.isEmpty ? 0 : ringWidth, above: above)
        } else {
            size = selectorVisible ? selectorSize : (petViewModel.isHoverVisible ? hoverSize : NSSize(width: 76, height: 76))
        }
        return MiniProgressLayout.bottomRightFrame(in: visibleFrame, size: size)
    }

    private var accessibilityReduceMotion: Bool {
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }

    private func animationDuration(_ duration: TimeInterval, animated: Bool) -> TimeInterval {
        guard animated else { return 0 }
        return accessibilityReduceMotion ? min(duration, 0.1) : duration
    }

    private func publish(_ item: MiniProgressItem, id: String) {
        recordWork(item)
        viewModels[id]?.item = item
        if let settings = item.focusTimer?.settings { viewModels[id]?.timerSettings = settings }
        refreshPetState()
    }

    /// Work counts while the timer runs, except during a Pomodoro break.
    private func recordWork(_ item: MiniProgressItem, working: Bool? = nil, isOpen: Bool = true, at now: Date = Date()) {
        guard item.type == .task, !isSleeping || working == false else { return }
        let isWorking = working ?? (!item.isPaused && (item.focusTimer.map { $0.phase == .work } ?? true))
        workHistory.update(taskID: item.id, title: item.title, listID: item.reminderListIdentifier,
                           working: isWorking, isOpen: isOpen, at: now)
    }

    static func itemByUpdatingProgress(
        _ item: MiniProgressItem,
        progress: Double
    ) -> MiniProgressItem {
        var updated = item
        let clampedProgress = min(max(progress, 0.0), 1.0)
        updated.progress = clampedProgress
        if !updated.sessions.isEmpty {
            updated.sessions[updated.sessions.count - 1].endProgress = clampedProgress
        }
        return updated
    }

    static func itemByAddingNote(
        _ item: MiniProgressItem,
        note: String,
        progress: Double? = nil,
        at date: Date = Date()
    ) -> MiniProgressItem {
        var updated = item
        let trimmed = note.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return updated }
        if !updated.sessions.isEmpty {
            updated.sessions[updated.sessions.count - 1].note = trimmed
        }
        updated.notes = trimmed
        var history = updated.noteHistory ?? []
        let noteProgress = min(max(progress ?? updated.progress, 0), 1)
        history.append(ProgressSegment(timestamp: date, progress: noteProgress, note: trimmed))
        updated.noteHistory = history
        return updated
    }

    static func itemByFinishingSession(
        _ item: MiniProgressItem,
        progress: Double,
        at date: Date = Date()
    ) -> MiniProgressItem {
        var updated = itemByUpdatingProgress(item, progress: min(progress, 0.9999))
        if !updated.sessions.isEmpty {
            updated.sessions[updated.sessions.count - 1].endProgress = updated.progress
            updated.sessions[updated.sessions.count - 1].endTime = date
        }
        return updated
    }
    
    @discardableResult
    func confirmForceEnd(id: String, progress: Double? = nil, note: String? = nil) -> Bool {
        guard let item = miniItems[id] else { return false }
        let alert = NSAlert()
        alert.messageText = "Force end this session?"
        alert.informativeText = "Stop timing \(item.title) and allow other task reminders. The task will not be deleted or marked complete. Progress and notes will be kept in a local recovery record."
        alert.addButton(withTitle: "Force End Session")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return false }
        let ended = forceEndSession(id: id, progress: progress, note: note)
        if !ended {
            let failure = NSAlert()
            failure.messageText = "Session could not be ended"
            failure.informativeText = "The recovery record could not be saved. Your session and notes are still open."
            failure.runModal()
        }
        return ended
    }

    /// Archive first; this escape path never calls task/Calendar persistence or marks completion.
    @discardableResult
    func forceEndSession(id: String, progress: Double? = nil, note: String? = nil,
                         reason: String = "Ended manually", at now: Date = Date()) -> Bool {
        guard var item = miniItems[id] else { return false }
        item = checkpoint(item, at: now)
        item = Self.itemByAddingNote(item, note: note ?? viewModels[id]?.draftNote ?? "",
                                    progress: progress ?? viewModels[id]?.draftProgress, at: now)
        item = Self.itemByUpdatingProgress(item, progress: progress ?? viewModels[id]?.draftProgress ?? item.progress)
        item.isPaused = true
        if !item.sessions.isEmpty { item.sessions[item.sessions.count - 1].endTime = now }
        // Never overwrite a recovery archive that cannot be decoded.
        if let data = defaults.data(forKey: recoveryKey),
           (try? JSONDecoder().decode([MiniProgressRecoveryRecord].self, from: data)) == nil {
            return false
        }
        let records = recoveryRecords + [MiniProgressRecoveryRecord(item: item, endedAt: now, reason: reason)]
        guard storeRecoveryRecords(records) else { return false }
        releasePlannedBlock(for: item)
        closeWindow(id: id)
        onSessionEnded?(item)
        onSessionReleased?()
        return true
    }

    private func releasePlannedBlock(for item: MiniProgressItem) {
        guard let blockID = item.plannedBlockID else { return }
        dailyPlan.releaseStartedBlock(id: blockID)
    }

    private func storeRecoveryRecords(_ records: [MiniProgressRecoveryRecord]) -> Bool {
        guard let data = try? JSONEncoder().encode(records) else { return false }
        defaults.set(data, forKey: recoveryKey)
        guard defaults.data(forKey: recoveryKey) == data else { return false }
        recoveryRecords = records
        return true
    }

    /// Only call with a complete, successfully synced task snapshot, never on sync failure.
    func reconcileSessions(availableTasks: [TaskItem]) {
        let tasks = Dictionary(availableTasks.map { ($0.id, $0) }, uniquingKeysWith: { _, last in last })
        for var item in Array(miniItems.values) where item.type == .task {
            let task = tasks[item.id]
            // Older session records kept the duration, but not the block ID. Restore
            // a binding only when the last saved plan identifies exactly one match.
            if item.plannedBlockID == nil, item.longTermAnchorID == nil,
               let duration = item.scheduledWorkMinutes {
                let family = availableTasks.first {
                    $0.hierarchy?.id == task?.hierarchy?.parentID && $0.hierarchy != nil
                }?.id
                let matches = dailyPlan.plannedCalendarBlocks.filter {
                    ($0.taskID == item.id || $0.taskID == family) &&
                        $0.state == .started && $0.durationMinutes == duration
                }
                if matches.count == 1 {
                    item.plannedBlockID = matches.first?.id
                    miniItems[item.id] = item
                    publish(item, id: item.id)
                    saveAllState()
                }
            }
            if task == nil || task?.isCompleted == true || task?.status == .completed {
                _ = forceEndSession(id: item.id, reason: task == nil ? "Task no longer available" : "Task already completed")
            }
        }
    }

    @discardableResult
    func retryRecoveryRecord(id: UUID) -> Bool {
        guard let index = recoveryRecords.firstIndex(where: { $0.id == id }) else { return false }
        let record = recoveryRecords[index]
        if record.savedAt != nil { return true }
        guard !hasMiniWindow(for: record.item.id), let acceptor = onRecoverySaved else { return false }
        // Recovery saves progress/notes only; it must not replay old timer analytics.
        let candidate = Self.itemByFinishingSession(record.item, progress: record.item.progress, at: record.endedAt)
        guard acceptor(candidate) else { return false }
        var records = recoveryRecords
        records[index].savedAt = Date()
        return storeRecoveryRecords(records)
    }

    func reviewRecoveryRecord(id: UUID) {
        guard let record = recoveryRecords.first(where: { $0.id == id }) else { return }
        let alert = NSAlert()
        alert.messageText = record.item.title
        let notes = (record.item.noteHistory ?? []).map(\.note).joined(separator: "\n")
        let status: String
        if let savedAt = record.savedAt {
            status = "Progress and notes saved at \(savedAt.formatted()). Timing history stays here."
        } else if record.item.type == .task {
            status = "Retry saves progress and notes to an unfinished task without reducing newer progress. Timing history stays here. It cannot be saved while that task has another open session."
        } else {
            status = "Timing history and notes are kept in this local record."
        }
        alert.informativeText = "\(record.reason) • \(record.endedAt.formatted())\nProgress: \(Int(record.item.progress * 100))% • Time: \(MiniProgressPetState.formatTime(record.item.elapsedTime))\n\(notes.isEmpty ? record.item.notes : notes)\n\n\(status)"
        alert.addButton(withTitle: "Close")
        if record.savedAt == nil, record.item.type == .task {
            alert.addButton(withTitle: "Retry Saving")
        }
        if alert.runModal() == .alertSecondButtonReturn, !retryRecoveryRecord(id: id) {
            let failure = NSAlert()
            failure.messageText = "Could not save recovery record"
            failure.informativeText = "The task may be unavailable, already completed, or have another open session. Your local recovery record has been kept."
            failure.runModal()
        }
    }

    func saveAllState() {
        checkpointElapsedTimes()
        if let itemsData = try? JSONEncoder().encode(miniItems) {
            defaults.set(itemsData, forKey: stateKey)
        }
        if let startsData = try? JSONEncoder().encode(startTimes) {
            defaults.set(startsData, forKey: startTimesKey)
        }
    }

    private func checkpointElapsedTimes(now: Date = Date()) {
        for (id, original) in miniItems where !original.isPaused {
            let item = checkpoint(original, at: now)
            miniItems[id] = item
            publish(item, id: id)
            announceTimerIfNeeded(item)
        }
    }

    func restoreAllState() {
        guard let itemsData = defaults.data(forKey: stateKey),
              let restoredItems = try? JSONDecoder().decode([String: MiniProgressItem].self, from: itemsData) else {
            return
        }
        let restoredStartTimes: [String: Date]
        if let startsData = defaults.data(forKey: startTimesKey),
           let decoded = try? JSONDecoder().decode([String: Date].self, from: startsData) {
            restoredStartTimes = decoded
        } else {
            restoredStartTimes = [:]
        }
        isRestoringState = true
        for var item in restoredItems.values.sorted(by: { $0.title < $1.title }) {
            guard miniWindows[item.id] == nil else { continue }
            // An archive is written before active state is removed. Do not resurrect that
            // same session if the process exited between those two writes.
            guard !recoveryRecords.contains(where: {
                $0.item.id == item.id && $0.item.sessions.last?.startTime == item.sessions.last?.startTime
            }) else { continue }
            _ = show(
                title: item.title,
                id: item.id,
                progress: item.progress,
                estimatedMinutes: item.estimatedMinutes,
                type: item.type,
                scheduledWorkMinutes: item.scheduledWorkMinutes,
                plannedBlockID: item.plannedBlockID
            )
            if var timer = item.focusTimer {
                timer.settings = timer.settings.normalized
                timer.recover(at: Date(), wasPaused: item.isPaused)
                item.focusTimer = timer
                item.isPaused = item.isPaused || timer.phase.isRunning
                if let alert = timer.alertID { notifiedTimerAlerts[item.id] = alert }
            }
            miniItems[item.id] = item
            publish(item, id: item.id)
            if item.isPaused {
                startTimes[item.id] = restoredStartTimes[item.id] ?? Date().addingTimeInterval(-item.elapsedTime)
            } else {
                startTimes[item.id] = Self.resumedStartDate(elapsedTime: item.elapsedTime, now: Date())
            }
        }
        isRestoringState = false
        refreshPetState()
        collapseAllToPet(animated: false)
        saveAllState()
    }
}

// MARK: Moving the pill

extension MiniProgressController: PillDragHandling {
    private func makePillDraggable(_ panel: InteractivePanel) {
        guard openDashboard != nil else { return }
        panel.pillDragBandHeight = MiniProgressLayout.companionInset + MiniProgressLayout.companionHeight
        panel.pillDragHandler = self
    }

    func pillDragBegan(in panel: NSWindow) {
        hoverWorkItem?.cancel()
        let screen = panel.screen ?? activeScreen()
        let clear = MiniProgressLayout.clearArea(on: screen)
        let fitted = screen.map { fittedPillMove(clear: clear, screen: $0) } ?? .zero
        pillDrag = (NSEvent.mouseLocation, fitted, screen)
        if let screen {
            // The pill's row now, and where it sits with no move: the area grows left and up from there.
            let timerWidth = panel === petPanel
                ? (miniItems.isEmpty ? 0 : MiniProgressLayout.companionPetSize + 2 * MiniProgressLayout.companionRingPadding)
                : MiniProgressLayout.compactSize.width
            let rowWidth = MiniProgressLayout.companionSize(timerWidth: timerWidth).width - 2 * MiniProgressLayout.companionInset
            let row = NSRect(x: panel.frame.maxX - MiniProgressLayout.companionInset - rowWidth,
                             y: panel.frame.minY + MiniProgressLayout.companionInset,
                             width: rowWidth, height: MiniProgressLayout.companionHeight)
            let home = row.offsetBy(dx: fitted.x, dy: -fitted.y)
            let limit = MiniProgressLayout.pillMoveLimit(clearArea: clear, screenFrame: screen.frame)
            let area = NSRect(x: home.minX - limit.width, y: home.minY,
                              width: home.width + limit.width, height: home.height + limit.height)
            pillDragArea.show(area, below: panel)
        }
    }

    func pillDragMoved() {
        guard let drag = pillDrag, let screen = drag.screen else { return }
        let mouse = NSEvent.mouseLocation
        let wanted = CGPoint(x: drag.move.x - (mouse.x - drag.mouse.x), y: drag.move.y + (mouse.y - drag.mouse.y))
        let clear = MiniProgressLayout.clearArea(on: screen)
        let limit = MiniProgressLayout.pillMoveLimit(clearArea: clear, screenFrame: screen.frame)
        pillMove = MiniProgressLayout.clampedPillMove(wanted, limit: limit)
        pillDragArea.showStops(left: wanted.x >= limit.width, right: wanted.x <= 0,
                               top: wanted.y >= limit.height, bottom: wanted.y <= 0)
        followPill(animated: false)
    }

    func pillDragEnded() {
        pillDrag = nil
        pillDragArea.hide()
        MiniProgressLayout.savePillMove(pillMove, defaults)
    }

    /// Puts the pill back in the bottom-right corner, from the menu bar menu or VoiceOver.
    func resetPillPosition() {
        pillMove = .zero
        MiniProgressLayout.savePillMove(.zero, defaults)
        followPill(animated: true)
    }

    /// VoiceOver's move actions: 20 points at a time, within the same area as dragging.
    func nudgePill(left: CGFloat, up: CGFloat) {
        guard let screen = activeScreen() else { return }
        let clear = MiniProgressLayout.clearArea(on: screen)
        let limit = MiniProgressLayout.pillMoveLimit(clearArea: clear, screenFrame: screen.frame)
        let current = fittedPillMove(clear: clear, screen: screen)
        pillMove = MiniProgressLayout.clampedPillMove(CGPoint(x: current.x + left, y: current.y + up), limit: limit)
        MiniProgressLayout.savePillMove(pillMove, defaults)
        followPill(animated: true)
    }

    /// Moves whichever companion window is showing, and the add window above it.
    private func followPill(animated: Bool) {
        var target: (NSWindow, NSRect)?
        if let id = visibleTaskID, let panel = miniWindows[id], panel.isVisible {
            target = (panel, progressFrame(size: panel.frame.size))
        } else if let petPanel, petPanel.isVisible {
            target = (petPanel, petFrame(selectorVisible: petViewModel.isSelectorVisible))
        }
        if let (window, frame) = target, window.frame != frame {
            if animated && !accessibilityReduceMotion {
                NSAnimationContext.runAnimationGroup { context in
                    context.duration = 0.2
                    window.animator().setFrame(frame, display: true)
                }
            } else {
                window.setFrame(frame, display: true)
            }
        }
        if Thread.isMainThread { MainActor.assumeIsolated { PillPanels.resizeAll() } }
    }
}
