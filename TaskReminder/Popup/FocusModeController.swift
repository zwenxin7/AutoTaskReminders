import AppKit
import Combine
import IOKit.pwr_mgt
import SwiftUI

/// What focus mode can ask of the session it shows. Everything goes through the pill's own session.
struct FocusModeActions {
    var pauseResume: () -> Bool
    var timerAction: (FocusTimerAction) -> Bool
    /// For choices that need session details, such as picking the next task.
    var openDetails: () -> Void
}

/// Theme, picker and control visibility, kept apart from the window so it can be tested.
final class FocusModeState: ObservableObject {
    static let idleDelay: TimeInterval = 3
    static let hintDuration: TimeInterval = 5

    @Published var theme: FocusModeTheme { didSet { if theme != oldValue { theme.save(defaults) } } }
    @Published var isPicking = false
    @Published private(set) var controlsVisible = true
    @Published private(set) var showsHint = true
    private let defaults: UserDefaults
    private var idleWork: DispatchWorkItem?
    private var hintWork: DispatchWorkItem?
    /// Replaceable so tests don't hide the pointer.
    var hidePointer: () -> Void = { NSCursor.setHiddenUntilMouseMoves(true) }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        theme = FocusModeTheme.load(defaults)
    }

    func didOpen() {
        isPicking = false
        showsHint = true
        hintWork?.cancel()
        let hint = DispatchWorkItem { [weak self] in self?.showsHint = false }
        hintWork = hint
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.hintDuration, execute: hint)
        noteActivity()
    }

    /// Pointer movement or a key brings the controls back; they and the pointer fade after a pause.
    func noteActivity() {
        if !controlsVisible { controlsVisible = true }
        idleWork?.cancel()
        let idle = DispatchWorkItem { [weak self] in self?.becomeIdle() }
        idleWork = idle
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.idleDelay, execute: idle)
    }

    func becomeIdle() {
        guard !isPicking else { return }
        controlsVisible = false
        hidePointer()
    }

    func didClose() {
        idleWork?.cancel(); hintWork?.cancel()
        isPicking = false
        controlsVisible = true
    }
}

/// One borderless window over a whole display, menu bar and Dock included. Popups that must not be
/// missed, such as planned reminders, are raised above it by `WindowPresenter`.
final class FocusModeController {
    static let shared = FocusModeController()
    static let windowLevel = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 1)
    static let popupLevel = NSWindow.Level(rawValue: windowLevel.rawValue + 1)

    let state: FocusModeState
    private(set) var sessionID: String?
    private var window: NSWindow?
    private var model: MiniProgressViewModel?
    private var actions: FocusModeActions?
    private var keyMonitor: Any?
    private var observers: [AnyCancellable] = []
    private var screenObserver: NSObjectProtocol?
    private var displayAssertion: IOPMAssertionID?
    private var previousApp: NSRunningApplication?
    /// Off in tests, so they don't activate the app or hold the display awake.
    var touchesSystem = true

    init(state: FocusModeState = FocusModeState()) {
        self.state = state
    }

    var isOpen: Bool { window != nil }
    var keepsDisplayAwake: Bool { displayAssertion != nil }
    func owns(_ window: NSWindow?) -> Bool { window != nil && window === self.window }

    func open(id: String, model: MiniProgressViewModel, actions: FocusModeActions, on screen: NSScreen?) {
        if isOpen { close(restoringApp: false) }
        guard let frame = (screen ?? NSScreen.main ?? NSScreen.screens.first)?.frame else { return }
        let window = FocusModeWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.level = Self.windowLevel
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        window.isOpaque = true
        window.backgroundColor = .black
        window.hasShadow = false
        window.isReleasedWhenClosed = false
        window.acceptsMouseMovedEvents = true
        window.contentView = NSHostingView(rootView: FocusModeView(
            model: model, state: state, actions: actions,
            onLeave: { [weak self] in self?.close() }
        ))
        window.setFrame(frame, display: false)
        self.window = window
        self.model = model
        self.actions = actions
        sessionID = id
        state.didOpen()

        if touchesSystem {
            let front = NSWorkspace.shared.frontmostApplication
            previousApp = front?.processIdentifier == ProcessInfo.processInfo.processIdentifier ? nil : front
            NSApp.activate(ignoringOtherApps: true)
        }
        raisePopups(to: Self.popupLevel)
        let fades = touchesSystem && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        window.alphaValue = fades ? 0 : 1
        window.makeKeyAndOrderFront(nil)
        if fades {
            NSAnimationContext.runAnimationGroup { $0.duration = 0.3; window.animator().alphaValue = 1 }
        }

        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.owns(event.window) else { return event }
            return self.handleKey(event) ? nil : event
        }
        model.$item
            .map { FocusModeReading(item: $0).isRunning }
            .removeDuplicates()
            .sink { [weak self] running in self?.setKeepAwake(running) }
            .store(in: &observers)
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in self?.fitToScreen() }
    }

    /// Leaves focus mode. The session, its timer and the pill stay exactly as they were.
    func close(restoringApp: Bool = true) {
        guard let window else { return }
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
        observers.removeAll()
        if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
        screenObserver = nil
        setKeepAwake(false)
        state.didClose()
        self.window = nil
        model = nil
        actions = nil
        sessionID = nil
        raisePopups(to: .modalPanel)
        let fades = touchesSystem && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if fades {
            NSAnimationContext.runAnimationGroup({ $0.duration = 0.25; window.animator().alphaValue = 0 },
                                                 completionHandler: { window.orderOut(nil); window.contentView = nil })
        } else {
            window.orderOut(nil)
            window.contentView = nil
        }
        if touchesSystem {
            NSCursor.setHiddenUntilMouseMoves(false)
            if restoringApp { previousApp?.activate() }
        }
        previousApp = nil
    }

    /// Called when a session ends for any reason, so focus mode never shows a closed session.
    func sessionEnded(id: String) {
        if sessionID == id { close() }
    }

    /// Esc leaves (or closes the theme picker first), Space pauses, T opens the theme picker.
    func handleKey(_ event: NSEvent) -> Bool {
        guard event.modifierFlags.intersection([.command, .control, .option]).isEmpty else { return false }
        state.noteActivity()
        switch event.keyCode {
        case 53:
            if state.isPicking { state.isPicking = false } else { close() }
            return true
        case 49:
            if let model, FocusModeReading(item: model.item).kind != .alert { _ = actions?.pauseResume() }
            return true
        default:
            guard event.charactersIgnoringModifiers?.lowercased() == "t" else { return false }
            state.isPicking.toggle()
            return true
        }
    }

    private func setKeepAwake(_ on: Bool) {
        if on, displayAssertion == nil {
            guard touchesSystem else { displayAssertion = 0; return }
            var id: IOPMAssertionID = 0
            let made = IOPMAssertionCreateWithName(kIOPMAssertionTypePreventUserIdleDisplaySleep as CFString,
                                                   IOPMAssertionLevel(kIOPMAssertionLevelOn),
                                                   "TaskReminder focus mode is showing a running timer" as CFString, &id)
            if made == kIOReturnSuccess { displayAssertion = id }
        } else if !on, let id = displayAssertion {
            if touchesSystem { IOPMAssertionRelease(id) }
            displayAssertion = nil
        }
    }

    private func fitToScreen() {
        guard let window else { return }
        let screen = window.screen ?? NSScreen.main ?? NSScreen.screens.first
        if let frame = screen?.frame, frame != window.frame { window.setFrame(frame, display: true) }
    }

    /// Popups already open when focus mode opens stay on top of it, and go back down when it closes.
    private func raisePopups(to level: NSWindow.Level) {
        guard touchesSystem else { return }
        let from: ClosedRange<Int> = level == Self.popupLevel
            ? NSWindow.Level.modalPanel.rawValue...NSWindow.Level.modalPanel.rawValue
            : Self.popupLevel.rawValue...Self.popupLevel.rawValue
        for other in NSApp.windows where other !== window && other.isVisible && from.contains(other.level.rawValue) {
            other.level = level
        }
    }
}

final class FocusModeWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}
