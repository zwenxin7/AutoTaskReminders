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
}

final class MiniProgressViewModel: ObservableObject {
    @Published var item: MiniProgressItem

    init(item: MiniProgressItem) {
        self.item = item
    }
}

struct MiniProgressLayout {
    static let expandedSize = NSSize(width: 340, height: 320)
    static let petIconSize = NSSize(width: 56, height: 56)
    static let petSelectorWidth: CGFloat = 300
    static let petSelectorRowHeight: CGFloat = 54
    static let screenMargin: CGFloat = 20

    static func petSelectorSize(taskCount: Int) -> NSSize {
        let count = min(max(taskCount, 1), 3)
        return NSSize(
            width: petSelectorWidth,
            height: 48 + CGFloat(count) * petSelectorRowHeight + 24
        )
    }

    static func bottomRightFrame(in visibleFrame: NSRect, size: NSSize) -> NSRect {
        NSRect(
            x: visibleFrame.maxX - size.width - screenMargin,
            y: visibleFrame.minY + screenMargin,
            width: size.width,
            height: size.height
        )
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

class MiniProgressController: NSObject {
    static let shared = MiniProgressController()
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
    private var isRestoringState = false
    private var presentationGeneration: UInt = 0
    private let maxWindows = 3
    
    /// Returns `true` only after the owning task/habit accepted its durable mutation. The mini
    /// window must not publish or persist a candidate state before that boundary succeeds.
    var onItemUpdated: ((String, MiniProgressItem) -> Bool)?
    
    func show(
        title: String,
        id: String,
        progress: Double,
        estimatedMinutes: Int,
        type: MiniItemType,
        longTermAnchorID: UUID? = nil,
        reminderListIdentifier: String? = nil
    ) -> Bool {
        if miniWindows[id] != nil {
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
        guard miniWindows.count < maxWindows else { return false }
        let item = MiniProgressItem(
            id: id, title: title, progress: progress,
            elapsedTime: 0, isPaused: false,
            estimatedMinutes: estimatedMinutes, notes: "",
            sessions: [ProgressSession(startTime: Date(), endTime: nil, startProgress: progress, endProgress: nil, note: "")],
            type: type,
            longTermAnchorID: longTermAnchorID,
            reminderListIdentifier: reminderListIdentifier
        )
        miniItems[id] = item
        let viewModel = MiniProgressViewModel(item: item)
        viewModels[id] = viewModel
        startTimes[id] = Date()
        guard Thread.isMainThread else {
            DispatchQueue.main.async {
                _ = self.show(
                    title: title,
                    id: id,
                    progress: progress,
                    estimatedMinutes: estimatedMinutes,
                    type: type,
                    longTermAnchorID: longTermAnchorID,
                    reminderListIdentifier: reminderListIdentifier
                )
            }
            return true
        }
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
            onAddNote: { [weak self] note, progress in
                self?.addNote(id: id, note: note, progress: progress) ?? false
            },
            onCollapseRequested: { [weak self] in
                self?.collapseAllToPet()
            }
        )
        let hosting = NSHostingView(rootView: view)
        let size = MiniProgressLayout.expandedSize
        hosting.frame = NSRect(origin: .zero, size: size)
        let panel = InteractivePanel(contentRect: NSRect(origin: .zero, size: size),
                            styleMask: [.titled, .resizable, .fullSizeContentView],
                            backing: .buffered, defer: false)
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary]
        panel.titlebarAppearsTransparent = true
        panel.titleVisibility = .hidden
        panel.isMovableByWindowBackground = true
        panel.isOpaque = false
        panel.backgroundColor = .clear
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
        return true
    }
    
    func updateProgress(for id: String, progress: Double) {
        setProgress(id: id, progress: progress)
    }
    
    func closeWindow(id: String) {
        let wasVisible = visibleTaskID == id
        timers[id]?.invalidate(); timers.removeValue(forKey: id)
        miniWindows[id]?.close(); miniWindows.removeValue(forKey: id)
        miniItems.removeValue(forKey: id); viewModels.removeValue(forKey: id); startTimes.removeValue(forKey: id)
        windowOrder.removeAll { $0 == id }
        if wasVisible { visibleTaskID = nil }
        refreshPetState()
        if miniItems.isEmpty {
            hidePet()
        } else if wasVisible || petPanel?.isVisible == true {
            showPet(animated: true)
        }
        saveAllState()
    }
    
    func closeAll() {
        for id in Array(miniWindows.keys) { closeWindow(id: id) }
        hidePet()
    }
    
    func hasMiniWindow(for id: String) -> Bool { miniWindows[id] != nil }
    
    func hasActiveTaskWindow() -> Bool {
        miniItems.values.contains { $0.type == .task }
    }
    
    func activeItem(for id: String) -> MiniProgressItem? { miniItems[id] }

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
    var activeTimerCountForTesting: Int { timers.count }
    var petHidesOnDeactivateForTesting: Bool? { petPanel?.hidesOnDeactivate }
    func taskPanelHidesOnDeactivateForTesting(id: String) -> Bool? {
        miniWindows[id]?.hidesOnDeactivate
    }

    func prepareForSleep() {
        checkpointElapsedTimes()
        collapseAllToPet(animated: false)
        timers.values.forEach { $0.invalidate() }
        timers.removeAll()
        saveAllState()
    }

    func resumeAfterWake() {
        let now = Date()
        for (id, item) in miniItems {
            if !item.isPaused {
                startTimes[id] = Self.resumedStartDate(elapsedTime: item.elapsedTime, now: now)
            }
            guard miniWindows[id] != nil, timers[id] == nil else { continue }
            timers[id] = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
                self?.updateTimer(id: id)
            }
            if let timer = timers[id] {
                RunLoop.main.add(timer, forMode: .common)
            }
        }
        collapseAllToPet(animated: false)
    }

    static func resumedStartDate(elapsedTime: TimeInterval, now: Date) -> Date {
        now.addingTimeInterval(-max(0, elapsedTime))
    }
    
    @discardableResult
    private func togglePause(id: String) -> Bool {
        guard var item = miniItems[id] else { return false }
        var resumedStartTime: Date?
        if !item.isPaused, let start = startTimes[id] {
            item.elapsedTime = Date().timeIntervalSince(start)
        } else if item.isPaused {
            resumedStartTime = Date().addingTimeInterval(-item.elapsedTime)
        }
        item.isPaused.toggle()
        guard accept(item, id: id) else { return false }
        if let resumedStartTime {
            startTimes[id] = resumedStartTime
        }
        saveAllState()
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
    private func finishSession(id: String, progress: Double) -> Bool {
        guard var item = miniItems[id] else { return false }
        if !item.isPaused, let start = startTimes[id] {
            item.elapsedTime = max(item.elapsedTime, Date().timeIntervalSince(start))
        }
        item = Self.itemByFinishingSession(item, progress: progress)
        guard accept(item, id: id) else { return false }
        closeWindow(id: id)
        return true
    }
    
    private func updateTimer(id: String) {
        guard var item = miniItems[id], !item.isPaused, let start = startTimes[id] else { return }
        item.elapsedTime = Date().timeIntervalSince(start)
        miniItems[id] = item
        publish(item, id: id)
    }
    
    @discardableResult
    private func setProgress(id: String, progress: Double) -> Bool {
        guard var item = miniItems[id] else { return false }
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
            return false
        }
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
            hidePet()
            return
        }
        if visibleTaskID == nil,
           petPanel?.isVisible == true,
           !petViewModel.isSelectorVisible {
            refreshPetState()
            petPanel?.setFrame(petFrame(selectorVisible: false), display: true)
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
                guard let self, let panel else { return }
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
                        guard self.presentationGeneration == generation else {
                            if self.visibleTaskID != id { panel.orderOut(nil) }
                            return
                        }
                        panel.orderOut(nil)
                        panel.alphaValue = 1
                        panel.setFrame(self.expandedFrame(), display: false)
                    }
                }
            }
        }
    }

    /// Opens the shared selector only in response to a user click. Showing the passive pet itself
    /// never activates TaskReminder or steals focus from the user's current app.
    func showPetSelector() {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self] in self?.showPetSelector() }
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
        guard let petPanel else { return }
        let target = petFrame(selectorVisible: true)
        NSApp.activate(ignoringOtherApps: true)
        petPanel.makeKeyAndOrderFront(nil)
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
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self] in self?.restoreTask(id: id) }
            return
        }
        guard let panel = miniWindows[id] else { return }
        if visibleTaskID == id, panel.isVisible {
            WindowPresenter.bringToFront(panel, level: .floating)
            return
        }

        presentationGeneration &+= 1
        visibleTaskID = id
        miniWindows.forEach { otherID, otherPanel in
            if otherID != id { otherPanel.orderOut(nil) }
        }
        let source = petPanel?.frame ?? petFrame(selectorVisible: false)
        hidePet()
        let target = expandedFrame()
        panel.hidesOnDeactivate = false
        panel.alphaValue = 0
        panel.setFrame(accessibilityReduceMotion ? target : source, display: false)
        WindowPresenter.bringToFront(panel, level: .floating)
        NSAnimationContext.runAnimationGroup { context in
            context.duration = animationDuration(0.24, animated: true)
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().setFrame(target, display: true)
            panel.animator().alphaValue = 1
        }
    }

    func handleActiveSpaceChange() {
        collapseAllToPet()
        DispatchQueue.main.async { [weak self] in
            guard let self, self.petPanel?.isVisible == true else { return }
            self.petPanel?.setFrame(self.petFrame(selectorVisible: false), display: true)
        }
    }

    private func showPet(animated: Bool) {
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

    private func hidePet() {
        petViewModel.isSelectorVisible = false
        petPanel?.orderOut(nil)
    }

    private func ensurePetPanel() {
        guard petPanel == nil else { return }
        let view = MiniProgressPetView(
            model: petViewModel,
            onShowSelector: { [weak self] in self?.showPetSelector() },
            onHideSelector: { [weak self] in self?.hidePetSelector() },
            onSelectTask: { [weak self] id in self?.restoreTask(id: id) }
        )
        let hosting = FirstClickHostingView(rootView: view)
        let frame = petFrame(selectorVisible: false)
        hosting.frame = NSRect(origin: .zero, size: frame.size)
        let panel = InteractivePanel(
            contentRect: frame,
            styleMask: [.borderless, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary]
        panel.isReleasedWhenClosed = false
        panel.isMovableByWindowBackground = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.contentView = hosting
        petPanel = panel
    }

    private func refreshPetState() {
        let knownIDs = Set(windowOrder)
        let missingIDs = miniItems.keys.filter { !knownIDs.contains($0) }.sorted()
        let orderedIDs = windowOrder + missingIDs
        petViewModel.state = MiniProgressPetState(
            items: orderedIDs.compactMap { miniItems[$0] }
        )
    }

    private func activeScreen() -> NSScreen? {
        let mouseLocation = NSEvent.mouseLocation
        return NSScreen.screens.first { NSMouseInRect(mouseLocation, $0.frame, false) }
            ?? NSScreen.main
            ?? NSScreen.screens.first
    }

    private func expandedFrame() -> NSRect {
        let visibleFrame = activeScreen()?.visibleFrame
            ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        return MiniProgressLayout.bottomRightFrame(
            in: visibleFrame,
            size: MiniProgressLayout.expandedSize
        )
    }

    private func petFrame(selectorVisible: Bool) -> NSRect {
        let visibleFrame = activeScreen()?.visibleFrame
            ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let size = selectorVisible
            ? MiniProgressLayout.petSelectorSize(taskCount: miniItems.count)
            : MiniProgressLayout.petIconSize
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
        viewModels[id]?.item = item
        refreshPetState()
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
    
    func saveAllState() {
        checkpointElapsedTimes()
        if let itemsData = try? JSONEncoder().encode(miniItems) {
            UserDefaults.standard.set(itemsData, forKey: stateKey)
        }
        if let startsData = try? JSONEncoder().encode(startTimes) {
            UserDefaults.standard.set(startsData, forKey: startTimesKey)
        }
    }

    private func checkpointElapsedTimes(now: Date = Date()) {
        for (id, var item) in miniItems where !item.isPaused {
            guard let start = startTimes[id] else { continue }
            item.elapsedTime = max(item.elapsedTime, now.timeIntervalSince(start))
            miniItems[id] = item
            publish(item, id: id)
        }
    }
    
    func restoreAllState() {
        guard let itemsData = UserDefaults.standard.data(forKey: stateKey),
              let restoredItems = try? JSONDecoder().decode([String: MiniProgressItem].self, from: itemsData) else {
            return
        }
        let restoredStartTimes: [String: Date]
        if let startsData = UserDefaults.standard.data(forKey: startTimesKey),
           let decoded = try? JSONDecoder().decode([String: Date].self, from: startsData) {
            restoredStartTimes = decoded
        } else {
            restoredStartTimes = [:]
        }
        isRestoringState = true
        for item in restoredItems.values.sorted(by: { $0.title < $1.title }) {
            guard miniWindows[item.id] == nil else { continue }
            _ = show(
                title: item.title,
                id: item.id,
                progress: item.progress,
                estimatedMinutes: item.estimatedMinutes,
                type: item.type
            )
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
    }
}
