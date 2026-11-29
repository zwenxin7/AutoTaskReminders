import AppKit
import SwiftUI

@MainActor
final class LaterConfirmationModel: ObservableObject {
    @Published var change: LaterChange
    @Published var error: String?
    @Published var showsOptions = false { didSet { onActivityChange() } }
    var isHovering = false { didSet { onActivityChange() } }
    var onActivityChange: () -> Void = {}
    let coordinator: SmartLaterCoordinator
    let options = SmartLaterModel()

    init(change: LaterChange, coordinator: SmartLaterCoordinator) {
        self.change = change
        self.coordinator = coordinator
    }

    /// The session being changed must not count as busy.
    var request: LaterRequest {
        var value = change.request
        value.movingBlock = change.saved
        return value
    }

    var title: String {
        let day = LaterText.day(change.saved.startDate, now: Date())
        let label = ["Today", "Tomorrow"].contains(day) ? day.lowercased() : day
        return "\(change.original == nil ? "Planned for" : "Moved to") \(label), \(LaterText.range(change.saved.interval))"
    }

    func apply(_ slot: DateInterval, isSuggested: Bool) async {
        let save: () -> String? = { [self] in
            switch coordinator.change(change, to: slot) {
            case .success(let updated): change = updated; showsOptions = false; return nil
            case .failure(let failure): return failure.message
            }
        }
        error = isSuggested ? await options.confirm(slot, for: request, coordinator, save: save) : save()
    }
}

struct LaterConfirmationView: View {
    @ObservedObject var model: LaterConfirmationModel
    @ObservedObject var options: SmartLaterModel
    let onUndo: () -> Void

    init(model: LaterConfirmationModel, onUndo: @escaping () -> Void) {
        self.model = model
        self.options = model.options
        self.onUndo = onUndo
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(model.title).font(.system(size: 14, weight: .semibold)).monospacedDigit()
                Text(model.change.request.title).font(.system(size: 12)).foregroundColor(.textSecondary)
                    .lineLimit(2).help(model.change.request.title)
            }.fixedSize(horizontal: false, vertical: true).accessibilityElement(children: .combine)
            HStack(spacing: 6) {
                Button("Undo", action: onUndo).accessibilityIdentifier("later-undo")
                Button("Change") { model.error = nil; model.showsOptions.toggle() }
                    .accessibilityIdentifier("later-change")
                    .accessibilityValue(model.showsOptions ? "Expanded" : "Collapsed")
            }.buttonStyle(ReminderAlertButtonStyle())
            if let error = model.error {
                Text(error).font(.system(size: 12)).foregroundColor(.primaryRed).fixedSize(horizontal: false, vertical: true)
            }
            if model.showsOptions {
                Divider()
                Group {
                    if case .loading = options.calendarState {
                        ProgressView().controlSize(.small).accessibilityLabel("Checking your calendar")
                    } else {
                        if case .failed = options.calendarState {
                            Text("Your calendar couldn't be checked. You can still choose a time.")
                                .font(.system(size: 12)).foregroundColor(.textSecondary)
                        }
                        LaterOptionsView(request: model.request,
                            slots: options.suggestions(for: model.request, model.coordinator).slots
                                .filter { $0.start != model.change.saved.startDate },
                            review: { model.coordinator.review($0, for: model.request, events: options.events) }, now: Date(),
                            onSelect: { slot, isSuggested in Task { await model.apply(slot, isSuggested: isSuggested) } })
                    }
                }.task { await options.refresh(model.coordinator) }
            }
        }
        .disabled(options.isConfirming)
        .padding(14).frame(maxWidth: .infinity, alignment: .leading)
        .solidPanelStyle(cornerRadius: 12, borderWidth: 1)
        .onHover { model.isHovering = $0 }
        .onExitCommand { model.showsOptions = false }
    }
}

/// A passive panel above the desktop companion. It never counts as a reminder popup.
@MainActor
final class LaterConfirmationController: NSObject, NSWindowDelegate {
    static let shared = LaterConfirmationController()
    static let visibleSeconds: TimeInterval = 8
    private static let width: CGFloat = 350

    private var panel: NSPanel?
    private(set) var model: LaterConfirmationModel?
    private var dismissal: DispatchWorkItem?
    private var onUndone: () -> Void = {}

    func show(_ change: LaterChange, coordinator: SmartLaterCoordinator, takesFocus: Bool, onUndone: @escaping () -> Void) {
        close()
        let model = LaterConfirmationModel(change: change, coordinator: coordinator)
        model.onActivityChange = { [weak self] in self?.restartDismissal() }
        self.model = model
        self.onUndone = onUndone

        let content = FittingReminderAlert(width: Self.width, onHeightChange: { [weak self, weak model] height in
            guard let self, let model, self.model === model else { return }
            self.place(height: height)
        }) { [weak self] in LaterConfirmationView(model: model) { self?.undo() } }
        let host = FirstClickHostingView(rootView: content)
        host.sizingOptions = []
        let panel = InteractivePanel(contentRect: NSRect(x: 0, y: 0, width: Self.width, height: 110),
                                     styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = MiniProgressWindowPolicy.collectionBehavior
        panel.isReleasedWhenClosed = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.contentView = host
        panel.delegate = self
        self.panel = panel
        place(height: 110)
        if takesFocus { panel.makeKeyAndOrderFront(nil) } else { panel.orderFrontRegardless() }
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested, userInfo: [
            .announcement: "\(model.title). Undo and Change are available.",
            .priority: NSAccessibilityPriorityLevel.high.rawValue
        ])
        restartDismissal()
    }

    func undo() {
        guard let model else { return }
        if let error = model.coordinator.undo(model.change) { model.error = error; return }
        let completion = onUndone
        close()
        completion()
    }

    func close() {
        dismissal?.cancel(); dismissal = nil
        panel?.delegate = nil
        panel?.close(); panel = nil
        model = nil; onUndone = {}
    }

    var isVisible: Bool { panel?.isVisible == true }
    var frameForTesting: NSRect? { panel?.frame }

    func windowDidBecomeKey(_ notification: Notification) { restartDismissal() }
    func windowDidResignKey(_ notification: Notification) { restartDismissal() }

    /// Stays open while in use. VoiceOver users get more time to reach it.
    private func restartDismissal() {
        dismissal?.cancel(); dismissal = nil
        guard let model, let panel, !model.isHovering, !model.showsOptions, !panel.isKeyWindow else { return }
        let work = DispatchWorkItem { [weak self] in self?.close() }
        dismissal = work
        let delay = NSWorkspace.shared.isVoiceOverEnabled ? 30 : Self.visibleSeconds
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func place(height: CGFloat) {
        guard let panel else { return }
        let companion = MiniProgressController.shared.visibleCompanionFrame
        let mouse = NSEvent.mouseLocation
        let screen = companion.flatMap { frame in NSScreen.screens.first { $0.frame.intersects(frame) } }
            ?? NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main
        let bounds = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        panel.setFrame(Self.frame(height: height, above: companion, in: bounds), display: true)
    }

    static func frame(height: CGFloat, above companion: NSRect?, in bounds: NSRect) -> NSRect {
        let height = min(ceil(height), bounds.height - 2 * MiniProgressLayout.screenMargin)
        let right = companion.map { $0.maxX - MiniProgressLayout.companionInset } ?? bounds.maxX - MiniProgressLayout.screenMargin
        let bottom = companion?.maxY ?? bounds.minY + MiniProgressLayout.screenMargin
        return NSRect(x: max(bounds.minX, min(right, bounds.maxX) - width),
                      y: max(bounds.minY, min(bottom, bounds.maxY - height)), width: width, height: height)
    }
}
