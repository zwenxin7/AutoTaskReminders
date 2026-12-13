import AppKit
import SwiftUI

private final class PlanWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

/// The Plan window: what must be done by when, and the week it's spread over.
@MainActor
final class PlanWindowController: NSObject, NSWindowDelegate {
    static let shared = PlanWindowController()
    private(set) var window: NSWindow?
    let model = PlanWindowModel()

    var isVisible: Bool { window?.isVisible == true }

    func closeWindow() { window?.close() }

    /// Opens the window with one must-be-done-by item in view and highlighted.
    func showWindow(focusing commitmentID: String) {
        model.focus(commitmentID: commitmentID)
        showWindow()
    }

    /// Opens the window with the Mark sheet for one task.
    func showWindow(marking task: TaskItem) {
        model.markingTask = task
        showWindow()
    }

    func showWindow(on date: Date? = nil, page: PlanHomePage? = nil) {
        if let date { model.show(weekOf: date) }
        if let page { model.page = page }
        if window == nil {
            let hosting = NSHostingView(rootView: PlanHomeLiveView(model: model))
            hosting.sizingOptions = []
            let window = PlanWindow(
                contentRect: NSRect(origin: .zero, size: NSSize(width: 1490, height: 900)),
                styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                backing: .buffered, defer: false)
            window.setHostedContent(hosting)
            window.titlebarAppearsTransparent = true
            window.titleVisibility = .hidden
            window.title = "TaskReminder"
            window.backgroundColor = NSColor(Color(hex: PlanPalette.page))
            window.minSize = NSSize(width: 1180, height: 640)
            window.tabbingMode = .disallowed
            window.isReleasedWhenClosed = false
            window.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
            window.delegate = self
            window.center()
            self.window = window
        }
        if let window { WindowPresenter.bringToFront(window, level: .normal, makeMain: true) }
    }

    func windowDidResignKey(_ notification: Notification) {
        guard let window = notification.object as? NSWindow, window === self.window else { return }
        window.level = .normal
    }
}


/// The live home window: the Plan page with the stores, Data and Settings beside it.
struct PlanHomeLiveView: View {
    @ObservedObject var model: PlanWindowModel
    @ObservedObject private var statuses = CommitmentStatusStore.shared

    var body: some View {
        PlanHomeView(model: model, suggestionCount: statuses.suggestions.count,
                     plan: AnyView(PlanView(model: model)),
                     data: AnyView(PlanDataPage()),
                     settings: AnyView(PlanSettingsPage(suggestions: SuggestionSettingsStore.shared)))
    }
}
