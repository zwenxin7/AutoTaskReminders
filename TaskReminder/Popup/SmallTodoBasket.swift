import AppKit
import SwiftUI

/// Small To-Dos live in a basket on the bottom-right pill. Clicking the basket unfolds the list
/// above the pill; it folds back for Escape, the basket, or a click elsewhere. The reminder only
/// shakes the basket, so no window ever opens by itself.
@MainActor
final class SmallTodoBasketController: ObservableObject {
    static let shared = SmallTodoBasketController()
    static let width: CGFloat = 340
    static let foldDuration: TimeInterval = 0.18

    @Published private(set) var isOpen = false
    /// Drives the unfold: false while the window is ordered in or out.
    @Published private(set) var isUnfolded = false
    @Published private(set) var focusRequest = 0
    /// The basket shakes each time this changes.
    @Published private(set) var nudges = 0

    private(set) var panel: NSPanel?
    private var hosting: NSHostingView<AnyView>?
    private var clickMonitors: [Any] = []
    private var foldWork: DispatchWorkItem?
    /// The pill this list sits above.
    var companion: MiniProgressController = .shared
    var store: QuickTodoStore = .shared
    /// Replaceable in tests.
    var didClose: () -> Void = { QuickTodoScheduler.shared.resetCountdown() }
    var reduceMotion: () -> Bool = { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    func toggle() { isOpen ? close() : open() }

    /// Opening when already open just puts the cursor back in the add field.
    func open() {
        focusRequest &+= 1
        guard !isOpen else { return }
        foldWork?.cancel()
        AddTaskController.shared.close()
        companion.prepareForAddWindow()
        isOpen = true
        isUnfolded = false
        show()
        DispatchQueue.main.async { [weak self] in
            guard let self, self.isOpen else { return }
            withAnimation(self.reduceMotion() ? nil : .spring(response: 0.28, dampingFraction: 0.82)) { self.isUnfolded = true }
        }
        // Today's list was loaded at launch; refresh after the first frame so Core Data never delays the click.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in self?.store.prepareForToday() }
    }

    /// Folds back into the basket, then hides the window.
    func close() {
        guard isOpen else { return }
        isOpen = false
        stopWatchingClicks()
        let instant = reduceMotion()
        withAnimation(instant ? nil : .easeIn(duration: Self.foldDuration)) { isUnfolded = false }
        foldWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, !self.isOpen else { return }
            self.panel?.orderOut(nil)
        }
        foldWork = work
        if instant { work.perform() } else { DispatchQueue.main.asyncAfter(deadline: .now() + Self.foldDuration, execute: work) }
        didClose()
    }

    /// The reminder: a small shake, nothing opens.
    func nudge() {
        guard !isOpen else { return }
        nudges &+= 1
    }

    func owns(_ window: NSWindow?) -> Bool {
        var current = window
        while let window = current {
            if window === panel { return true }
            current = window.parent
        }
        return false
    }

    // MARK: Window

    private func show() {
        var panel = ensurePanel()
        resize()
        order(panel)
        if !FloatingPanelPresence.isOnActiveSpace(panel) {
            // A window kept since an earlier sleep can be left off a full-screen Space.
            panel = FloatingPanelPresence.replacement(for: panel)
            self.panel = panel
            order(panel)
            FloatingPanelPresence.record("open basket", panel, name: "Small To-Dos basket", rebuilt: true)
        }
        DispatchQueue.main.async { [weak self] in self?.resize() }
    }

    private func order(_ panel: NSPanel) {
        // Nonactivating: typing works here while the user's app stays active.
        panel.makeKeyAndOrderFront(nil)
        watchClicks()
    }

    func resize() {
        guard let panel, let hosting else { return }
        hosting.layoutSubtreeIfNeeded()
        let size = hosting.fittingSize
        guard size.width > 0, size.height > 0 else { return }
        var frame = MiniProgressLayout.bottomRightFrame(in: companion.companionArea(), size: size)
        // Sit just above the pill, whose window has the same margin and inset.
        frame.origin.y += MiniProgressLayout.companionHeight + MiniProgressLayout.companionPanelSpacing
        if panel.frame != frame { panel.setFrame(frame, display: true) }
    }

    private func ensurePanel() -> NSPanel {
        if let panel { return panel }
        let hosting = FirstClickHostingView(rootView: AnyView(SmallTodoBasketView(controller: self, store: store)))
        let panel = InteractivePanel(contentRect: NSRect(x: 0, y: 0, width: Self.width + 20, height: 300),
                                     styleMask: [.borderless, .fullSizeContentView, .nonactivatingPanel],
                                     backing: .buffered, defer: false)
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = MiniProgressWindowPolicy.collectionBehavior
        panel.isReleasedWhenClosed = false
        panel.isMovableByWindowBackground = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.contentView = hosting
        self.panel = panel
        self.hosting = hosting
        return panel
    }

    // MARK: Clicks elsewhere

    private func watchClicks() {
        guard clickMonitors.isEmpty else { return }
        let clicks: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        let global = MiniProgressController.addGlobalClickMonitor(clicks) { [weak self] _ in
            Task { @MainActor in self?.handleClick(in: nil) }
        }
        let local = NSEvent.addLocalMonitorForEvents(matching: clicks) { [weak self] event in
            let window = event.window
            MainActor.assumeIsolated { self?.handleClick(in: window) }
            return event
        }
        clickMonitors = [global, local].compactMap { $0 }
    }

    private func stopWatchingClicks() {
        clickMonitors.forEach(NSEvent.removeMonitor)
        clickMonitors = []
    }

    /// Folds for a click anywhere but this window and the pill. The pill's own buttons decide:
    /// the basket toggles, and the others close this list themselves.
    func handleClick(in window: NSWindow?) {
        guard isOpen else { return stopWatchingClicks() }
        if owns(window) || companion.ownsCompanionWindow(window) { return }
        // Input-method candidates belong to another process; choosing one is still typing here.
        if (panel?.firstResponder as? NSTextView)?.hasMarkedText() == true { return }
        close()
    }
}

/// The panels that open above the pill. Only one is open at a time.
@MainActor
enum PillPanels {
    static var isAnyOpen: Bool { AddTaskController.shared.isOpen || SmallTodoBasketController.shared.isOpen }

    static func closeAll() {
        AddTaskController.shared.close()
        SmallTodoBasketController.shared.close()
    }

    static func owns(_ window: NSWindow?) -> Bool {
        AddTaskController.shared.owns(window) || SmallTodoBasketController.shared.owns(window)
    }

    static func resizeAll() {
        AddTaskController.shared.resize()
        SmallTodoBasketController.shared.resize()
    }
}

// MARK: - View

struct SmallTodoBasketView: View {
    @ObservedObject var controller: SmallTodoBasketController
    @ObservedObject var store: QuickTodoStore
    @ObservedObject private var settings = SettingsManager.shared.settings
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var newTitle = ""
    @State private var showsDone = false
    @State private var listHeight: CGFloat = 0
    @FocusState private var addFieldFocused: Bool

    static let maxListHeight: CGFloat = 260
    /// The basket's centre, measured from the pill's right edge: it is the third 51-point icon from the right.
    static var unfoldAnchor: UnitPoint {
        let fromRight = MiniProgressLayout.companionIconWidth * 2.5
        return UnitPoint(x: (SmallTodoBasketController.width - fromRight) / SmallTodoBasketController.width, y: 1)
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            addRow
            reminderControls
            WorkspaceDivider()
            ScrollView {
                list
                    .background(GeometryReader { proxy in
                        Color.clear.preference(key: BasketListHeightKey.self, value: proxy.size.height)
                    })
            }
            .frame(height: min(max(listHeight, 1), Self.maxListHeight))
        }
        .frame(width: SmallTodoBasketController.width)
        .solidPanelStyle(cornerRadius: 14, borderWidth: 0.5, castsShadow: true)
        .scaleEffect(controller.isUnfolded || reduceMotion ? 1 : 0.12, anchor: Self.unfoldAnchor)
        .opacity(controller.isUnfolded ? 1 : 0)
        .padding(MiniProgressLayout.companionInset)
        .workspaceAppearance()
        .onPreferenceChange(BasketListHeightKey.self) { height in
            guard abs(height - listHeight) > 0.5 else { return }
            listHeight = height
            DispatchQueue.main.async { controller.resize() }
        }
        .onChange(of: controller.focusRequest) { _ in DispatchQueue.main.async { addFieldFocused = true } }
        .onExitCommand { controller.close() }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Small To-Dos")
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline, spacing: Spacing.sm) {
            Text("Small To-Dos").font(.system(size: 14, weight: .semibold))
            Text(remainingText).font(.system(size: 11)).foregroundColor(.textSecondary)
            Spacer()
            calendarSyncIndicator
        }
        .padding(.horizontal, 14)
        .padding(.top, 12)
        .padding(.bottom, 4)
    }

    @ViewBuilder
    private var calendarSyncIndicator: some View {
        switch store.calendarSyncStatus {
        case .idle, .synced:
            EmptyView()
        case .syncing:
            ProgressView()
                .controlSize(.small)
                .help("Syncing Small To-Dos with Apple Calendar")
                .accessibilityLabel("Syncing Small To-Dos with Apple Calendar")
        case .failed(let message):
            Image(systemName: "calendar.badge.exclamationmark")
                .foregroundColor(.primaryRed)
                .help(message)
                .accessibilityLabel("Small To-Dos calendar sync failed: \(message)")
        }
    }

    private var addRow: some View {
        TextField("Add a small to-do", text: $newTitle)
            .textFieldStyle(.plain)
            .font(.system(size: 14))
            .accessibilityIdentifier(TextInputIdentifier.quickTodoAdd.rawValue)
            .accessibilityLabel("New small to-do")
            .focused($addFieldFocused)
            .onSubmit(addTodo)
            .padding(.vertical, 6)
            .overlay(alignment: .bottom) {
                Rectangle().fill(addFieldFocused ? Color.primaryBlue : Color.borderColor).frame(height: 1)
            }
            .padding(.horizontal, 14)
            .padding(.bottom, 8)
    }

    private var reminderControls: some View {
        HStack(spacing: Spacing.sm) {
            Toggle("Remind me every", isOn: $settings.quickTodoRemindersEnabled)
                .toggleStyle(.checkbox)
                .onChange(of: settings.quickTodoRemindersEnabled) { enabled in
                    QuickTodoScheduler.shared.settingsDidChange(enabled: enabled)
                }
            CompactHoverDurationWheel(
                totalMinutes: $settings.quickTodoReminderIntervalMinutes,
                minimumMinutes: 1,
                maximumMinutes: 1_440,
                compactWidth: 92,
                labelStyle: .duration,
                accessibilityLabel: "Small To-Dos reminder interval"
            )
            .disabled(!settings.quickTodoRemindersEnabled)
            .onChange(of: settings.quickTodoReminderIntervalMinutes) { _ in
                QuickTodoScheduler.shared.intervalDidChange()
            }
            Spacer()
        }
        .font(.system(size: 11))
        .foregroundColor(.textSecondary)
        .help("The basket shakes when it's time; nothing opens by itself.")
        .padding(.horizontal, 14)
        .padding(.bottom, 8)
    }

    @ViewBuilder
    private var list: some View {
        LazyVStack(alignment: .leading, spacing: 0) {
            if store.items.isEmpty {
                message("The basket is empty", "Drop a small thing in when it comes to mind.")
            } else {
                ForEach(store.incompleteItems) { item in row(item) }
                if store.incompleteItems.isEmpty {
                    message("All small things are done", "Nice. Anything else?")
                }
                if !store.completedTodayItems.isEmpty {
                    Button {
                        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.15)) { showsDone.toggle() }
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "chevron.right")
                                .font(.system(size: 8, weight: .bold))
                                .rotationEffect(.degrees(showsDone ? 90 : 0))
                            Text("DONE TODAY · \(store.completedTodayItems.count)")
                                .font(.system(size: 11, weight: .semibold))
                        }
                        .foregroundColor(.textSecondary)
                        .padding(.horizontal, 8)
                        .padding(.top, 8)
                        .padding(.bottom, 4)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Done today, \(store.completedTodayItems.count)")
                    .accessibilityValue(showsDone ? "Shown" : "Folded")
                    if showsDone {
                        ForEach(store.completedTodayItems) { item in row(item) }
                    }
                }
            }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 6)
    }

    private func row(_ item: QuickTodoItem) -> some View {
        QuickTodoRow(
            item: item,
            onToggle: {
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.25)) {
                    store.setCompleted(item, completed: !item.isCompleted)
                }
            },
            onRename: { store.rename(item, to: $0) },
            onDelete: { withAnimation(reduceMotion ? nil : .easeIn(duration: 0.2)) { store.delete(item) } }
        )
        .transition(.asymmetric(insertion: .opacity, removal: .opacity.combined(with: .move(edge: .trailing))))
    }

    private func message(_ title: String, _ detail: String) -> some View {
        VStack(spacing: 2) {
            Text(title).font(.system(size: 13, weight: .medium))
            Text(detail).font(.system(size: 12)).foregroundColor(.textSecondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 18)
    }

    private var remainingText: String {
        let count = store.incompleteItems.count
        if count > 0 { return "\(count) left" }
        return store.items.isEmpty ? "" : "All done"
    }

    private func addTodo() {
        guard store.add(title: newTitle) != nil else { return }
        newTitle = ""
        addFieldFocused = true
    }
}

private struct BasketListHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

struct QuickTodoRow: View {
    let item: QuickTodoItem
    let onToggle: () -> Void
    let onRename: (String) -> Void
    let onDelete: () -> Void

    @State private var draftTitle: String
    @State private var isHovered = false
    @FocusState private var titleFocused: Bool

    init(
        item: QuickTodoItem,
        onToggle: @escaping () -> Void,
        onRename: @escaping (String) -> Void,
        onDelete: @escaping () -> Void
    ) {
        self.item = item
        self.onToggle = onToggle
        self.onRename = onRename
        self.onDelete = onDelete
        _draftTitle = State(initialValue: item.title)
    }

    var body: some View {
        HStack(spacing: 8) {
            Button(action: onToggle) {
                Image(systemName: item.isCompleted ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 17))
                    .foregroundColor(item.isCompleted ? .primaryGreen : .textSecondary)
                    .frame(width: 22, height: 22)
            }
            .buttonStyle(.plain)
            .help(item.isCompleted ? "Mark as not done" : "Mark as done")
            .accessibilityLabel(item.isCompleted ? "Mark \(item.title) as not done" : "Mark \(item.title) as done")

            TextField("To-do title", text: $draftTitle)
                .textFieldStyle(.plain)
                .accessibilityIdentifier(TextInputIdentifier.quickTodoTitle.rawValue)
                .font(.system(size: 13))
                .foregroundColor(item.isCompleted ? .textSecondary : .textPrimary)
                .strikethrough(item.isCompleted, color: .textSecondary)
                .focused($titleFocused)
                .onSubmit(commitRename)
                .onChange(of: titleFocused) { focused in
                    if !focused { commitRename() }
                }
                .onChange(of: item.title) { title in
                    if !titleFocused { draftTitle = title }
                }

            Button(action: onDelete) {
                Image(systemName: "trash")
                    .font(.system(size: 12))
                    .foregroundColor(.textSecondary)
                    .frame(width: 24, height: 24)
            }
            .buttonStyle(.plain)
            // Dim until hovered, but never hidden, so VoiceOver and keyboard users can still delete.
            .opacity(isHovered || titleFocused ? 1 : 0.35)
            .help("Delete")
            .accessibilityLabel("Delete \(item.title)")
        }
        .padding(.leading, 8)
        .padding(.trailing, 4)
        .frame(minHeight: 32)
        .background(RoundedRectangle(cornerRadius: 7).fill(Color.primary.opacity(isHovered ? 0.06 : 0)))
        .contentShape(Rectangle())
        .onHover { isHovered = $0 }
    }

    private func commitRename() {
        let trimmed = draftTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            draftTitle = item.title
            return
        }
        if trimmed != item.title {
            draftTitle = trimmed
            onRename(trimmed)
        }
    }
}
