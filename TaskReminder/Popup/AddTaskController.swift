import AppKit
import SwiftUI

/// The window that opens from + in the bottom-right pill. It keeps its draft while closed,
/// so closing it, opening the timer or switching Spaces never loses what was typed.
@MainActor
final class AddTaskController: ObservableObject {
    static let shared = AddTaskController()
    static let messageDuration: TimeInterval = 8

    enum Phase: Equatable { case closed, editing, added }

    @Published var draft = NewTaskDraft()
    @Published private(set) var phase: Phase = .closed
    @Published private(set) var lists: [ReminderListSnapshot] = []
    @Published private(set) var isSaving = false
    /// True while the save in progress will also start the task's timer.
    @Published private(set) var isStarting = false
    @Published var errorMessage: String?
    @Published private(set) var lastAdded: TaskItem?
    @Published private(set) var focusRequest = 0

    var isOpen: Bool { phase == .editing }
    var hasWaitingDraft: Bool { phase != .editing && !draft.isEmpty }

    private(set) var panel: NSPanel?
    private var hosting: NSHostingView<AnyView>?
    private var clickMonitors: [Any] = []
    private var messageTimer: Timer?
    private var undoneDraft: NewTaskDraft?
    var now: () -> Date = { Date() }
    var calendar: Calendar = .autoupdatingCurrent
    /// The pill this window sits above.
    var companion: MiniProgressController = .shared
    // Replaceable in tests, so they never reach Apple Reminders.
    var loadLists: () async throws -> (lists: [ReminderListSnapshot], defaultID: String?) = {
        try await ReminderSyncEngine.shared.newTaskLists()
    }
    var addTask: (NewTaskDraft) async throws -> NewTaskResult = { try await ReminderSyncEngine.shared.addTask($0) }
    var removeTask: (TaskItem) async throws -> Void = { try await ReminderSyncEngine.shared.removeAddedTask($0) }
    var queueReview: (TaskItem) -> Void = {
        TaskScheduler.shared.enqueueNewTask($0, reviewAfter: TaskScheduler.classificationSkipInterval)
    }
    var dropReview: (String) -> Void = { TaskScheduler.shared.removeFromReview(taskID: $0) }
    var startTimer: (TaskItem) -> Bool = { TaskScheduler.shared.startTask($0) }
    private(set) var saveTask: Task<Void, Never>?

    // MARK: Opening and closing

    func toggle() { isOpen ? close() : open() }

    func open() {
        messageTimer?.invalidate()
        // Only one panel opens above the pill.
        SmallTodoBasketController.shared.close()
        companion.prepareForAddWindow()
        phase = .editing
        refreshLists()
        show()
        focusRequest &+= 1
    }

    /// Keeps the draft. Clicking +, Escape, a click elsewhere and opening the timer all end here.
    func close() {
        guard phase != .closed else { return }
        messageTimer?.invalidate()
        phase = .closed
        stopWatchingClicks()
        panel?.orderOut(nil)
    }

    func clear() {
        draft = NewTaskDraft(listID: draft.listID)
        errorMessage = nil
        focusRequest &+= 1
    }

    func owns(_ window: NSWindow?) -> Bool {
        var current = window
        while let window = current {
            if window === panel { return true }
            current = window.parent
        }
        return false
    }

    // MARK: Editing

    func rate(_ assessment: PriorityAssessment?) {
        guard let assessment else { return }
        draft = NewTaskRules.rating(draft, as: assessment, now: now(), calendar: calendar)
    }

    func setDueOffset(_ offset: Int) {
        let today = calendar.startOfDay(for: now())
        let date = offset < 0 ? nil : calendar.date(byAdding: .day, value: offset, to: today)
        if let updated = NewTaskRules.settingDueDate(draft, to: date, now: now(), calendar: calendar) { draft = updated }
    }

    var dueOffset: Int {
        guard let due = draft.dueDate else { return -1 }
        return calendar.dateComponents([.day], from: calendar.startOfDay(for: now()), to: calendar.startOfDay(for: due)).day ?? 0
    }

    // MARK: Saving

    /// Adds the task and starts its timer, for work the user wants to begin without planning it.
    func start() { save(andStart: true) }

    func save(andStart: Bool = false) {
        guard !isSaving, !draft.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        isSaving = true
        isStarting = andStart
        errorMessage = nil
        let submitted = draft
        saveTask = Task { @MainActor in
            defer { isSaving = false; isStarting = false }
            do {
                let result = try await addTask(submitted)
                // Tasks added here are never reviewed, rated or not. Only a task whose details
                // couldn't be saved goes to review, since a later sync would treat it as new anyway.
                if !result.detailsSaved { queueReview(result.task) }
                lastAdded = result.task
                undoneDraft = submitted
                // Keep anything typed while saving.
                draft = draft == submitted ? NewTaskDraft(listID: submitted.listID) : draft
                if !result.detailsSaved { errorMessage = "Added, but its rating and estimates couldn't be saved." }
                if andStart {
                    // The running timer is the confirmation, so there's no message. A started task can't be undone anyway.
                    if startTimer(result.task) {
                        if result.detailsSaved { lastAdded = nil; undoneDraft = nil; close(); return }
                    } else {
                        errorMessage = "Added, but its timer couldn't start."
                    }
                }
                showMessage()
            } catch {
                errorMessage = (error as? NewTaskError)?.errorDescription
                    ?? "Couldn't add this to Apple Reminders. Nothing was lost. (\(error.localizedDescription))"
                if phase == .editing { focusRequest &+= 1 }
            }
        }
    }

    func undo() {
        guard let task = lastAdded else { return }
        messageTimer?.invalidate()
        if let reason = undoBlocker(for: task) {
            errorMessage = reason
            showMessage()
            return
        }
        saveTask = Task { @MainActor in
            do {
                try await removeTask(task)
                dropReview(task.id)
                lastAdded = nil
                errorMessage = nil
                // Never replace a newer draft.
                if draft.isEmpty, let undoneDraft { draft = undoneDraft }
                undoneDraft = nil
                open()
            } catch {
                errorMessage = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                showMessage()
            }
        }
    }

    private func undoBlocker(for task: TaskItem) -> String? {
        if companion.hasMiniWindow(for: task.id) { return "This task has started, so it was kept." }
        if DailyPlanManager.shared.hasCalendarBlocks(for: task.id) { return "This task has been planned, so it was kept." }
        if FocusStore.shared.containsAnywhere(task.id) { return "This task is in Focus, so it was kept." }
        return nil
    }

    // MARK: Message after adding

    func messageHoverChanged(_ hovering: Bool) {
        messageTimer?.invalidate()
        if !hovering { scheduleMessageEnd() }
    }

    private func showMessage() {
        phase = .added
        stopWatchingClicks()
        show()
        scheduleMessageEnd()
    }

    private func scheduleMessageEnd() {
        messageTimer?.invalidate()
        messageTimer = Timer.scheduledTimer(withTimeInterval: Self.messageDuration, repeats: false) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.phase == .added else { return }
                self.lastAdded = nil
                self.errorMessage = nil
                self.close()
            }
        }
    }

    // MARK: Lists

    private func refreshLists() {
        Task { @MainActor in
            guard let (lists, defaultID) = try? await loadLists() else {
                if self.lists.isEmpty { errorMessage = NewTaskError.unavailable.errorDescription }
                return
            }
            self.lists = lists
            if errorMessage == NewTaskError.unavailable.errorDescription { errorMessage = nil }
            if !lists.contains(where: { $0.calendarIdentifier == draft.listID }) { draft.listID = defaultID }
        }
    }

    // MARK: Window

    private func show() {
        var panel = ensurePanel()
        resize()
        order(panel)
        if !FloatingPanelPresence.isOnActiveSpace(panel) {
            // A window kept since an earlier sleep can be left off a full-screen Space.
            // A new one, holding the same draft, joins it.
            panel = FloatingPanelPresence.replacement(for: panel)
            self.panel = panel
            order(panel)
            FloatingPanelPresence.record("open +", panel, name: "add window", rebuilt: true)
        }
        DispatchQueue.main.async { [weak self] in self?.resize() }
    }

    private func order(_ panel: NSPanel) {
        if phase == .editing {
            // Nonactivating: typing works here while the user's app stays active.
            panel.makeKeyAndOrderFront(nil)
            watchClicks()
        } else {
            panel.orderFrontRegardless()
        }
    }

    func resize() {
        guard let panel, let hosting else { return }
        hosting.layoutSubtreeIfNeeded()
        let size = hosting.fittingSize
        guard size.width > 0, size.height > 0 else { return }
        let visible = companion.companionArea()
        var frame = MiniProgressLayout.bottomRightFrame(in: visible, size: size)
        // Sit just above the pill, whose window has the same margin and inset.
        frame.origin.y += MiniProgressLayout.companionHeight + MiniProgressLayout.companionPanelSpacing
        if panel.frame != frame { panel.setFrame(frame, display: true) }
    }

    private func ensurePanel() -> NSPanel {
        if let panel { return panel }
        let hosting = FirstClickHostingView(rootView: AnyView(AddTaskWindowView(controller: self)))
        let panel = InteractivePanel(contentRect: NSRect(x: 0, y: 0, width: 392, height: 260),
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

    /// Closes for a click anywhere but this window and the pill. The click still reaches what was clicked.
    /// The pill's own buttons decide what happens: + toggles, and the others close this window themselves.
    func handleClick(in window: NSWindow?) {
        guard phase == .editing else { return stopWatchingClicks() }
        if owns(window) || companion.ownsCompanionWindow(window) { return }
        // Input-method candidates belong to another process; choosing one is still typing here.
        if (panel?.firstResponder as? NSTextView)?.hasMarkedText() == true { return }
        close()
    }
}

// MARK: - View

struct AddTaskWindowView: View {
    @ObservedObject var controller: AddTaskController
    @ObservedObject private var listThemes = ListThemeStore.shared
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var titleFocused: Bool

    static let width: CGFloat = 372

    var body: some View {
        Group {
            switch controller.phase {
            case .added: message
            default: editor
            }
        }
        .frame(width: Self.width)
        .solidPanelStyle(cornerRadius: CornerRadius.card, borderWidth: 0.5, castsShadow: true)
        .padding(MiniProgressLayout.companionInset)
        .workspaceAppearance()
        .onChange(of: controller.phase) { _ in DispatchQueue.main.async { controller.resize() } }
        .onChange(of: controller.errorMessage) { _ in DispatchQueue.main.async { controller.resize() } }
    }

    private var editor: some View {
        VStack(alignment: .leading, spacing: 10) {
            TextField("New task", text: $controller.draft.title)
                .textFieldStyle(.plain)
                .font(.system(size: 16))
                .focused($titleFocused)
                .onSubmit { controller.save() }
                .accessibilityLabel("Task name")
                .accessibilityIdentifier(TextInputIdentifier.newTaskTitle.rawValue)
                .padding(.vertical, 4)
                .overlay(alignment: .bottom) {
                    Rectangle().fill(titleFocused ? Color.primaryBlue : Color.borderColor).frame(height: 1)
                }

            HStack(alignment: .top, spacing: 14) {
                PriorityMapView(assessment: Binding(get: { controller.draft.assessment }, set: controller.rate),
                                presentation: .reminder)
                VStack(spacing: 2) {
                    field("Due") {
                        CompactHoverWheelPicker(selection: Binding(get: { controller.dueOffset }, set: controller.setDueOffset),
                                                options: dueOptions, compactWidth: 92,
                                                accessibilityLabel: "Due date", panelAlignment: .trailing)
                    }
                    field("Time") {
                        CompactHoverWheelPicker(
                            selection: $controller.draft.durationMinutes,
                            options: stride(from: NewTaskRules.durationRange.lowerBound,
                                            through: NewTaskRules.durationRange.upperBound,
                                            by: NewTaskRules.durationStep).map {
                                HoverWheelOption(value: $0, title: HoverWheelRules.durationTitle(minutes: $0))
                            },
                            compactWidth: 92, accessibilityLabel: "Time needed", panelAlignment: .trailing)
                    }
                    field("Difficulty") {
                        CompactHoverWheelPicker(selection: $controller.draft.difficulty,
                                                options: (1...10).map { HoverWheelOption(value: $0, title: "\($0) / 10") },
                                                compactWidth: 92, accessibilityLabel: "Difficulty", panelAlignment: .trailing)
                    }
                }
            }
            .zIndex(10)

            Text(statusText)
                .font(.system(size: 11))
                .foregroundColor(controller.errorMessage == nil ? .textSecondary : .primaryRed)
                .fixedSize(horizontal: false, vertical: true)

            Divider()
            HStack(spacing: 8) {
                listMenu
                Spacer(minLength: 0)
                if !controller.draft.isEmpty {
                    Button("Clear", action: controller.clear)
                        .buttonStyle(.plain).foregroundColor(.textSecondary)
                        .disabled(controller.isSaving)
                }
                Button(action: controller.start) {
                    Label(controller.isStarting ? "Starting…" : "Start", systemImage: "play.fill")
                }
                    .buttonStyle(SecondaryButtonStyle())
                    .keyboardShortcut(.return, modifiers: .command)
                    .help("Add the task and start its timer (⌘Return)")
                    .disabled(controller.isSaving || controller.draft.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                Button(controller.isSaving && !controller.isStarting ? "Adding…" : (controller.errorMessage == nil ? "Add" : "Try Again"),
                       action: { controller.save() })
                    .buttonStyle(PrimaryButtonStyle(color: .primaryBlue))
                    .disabled(controller.isSaving || controller.draft.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .font(.system(size: 12))
        .padding(12)
        .disabled(controller.isSaving)
        .onExitCommand(perform: controller.close)
        .onAppear { focusTitle() }
        .onChange(of: controller.focusRequest) { _ in focusTitle() }
    }

    private func field<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        HStack(spacing: 4) {
            Text(title).foregroundColor(.textSecondary).lineLimit(1).fixedSize()
            Spacer(minLength: 0)
            content()
        }
        .frame(height: 30)
    }

    private var statusText: String {
        if let error = controller.errorMessage { return error }
        if let assessment = controller.draft.assessment { return assessment.summary }
        return "Priority is optional."
    }

    private var dueOptions: [HoverWheelOption<Int>] {
        let now = controller.now(), calendar = controller.calendar
        let today = calendar.startOfDay(for: now)
        let none = controller.draft.assessment == nil ? [HoverWheelOption(value: -1, title: "None")] : []
        return none + (0...365).map { offset in
            let date = calendar.date(byAdding: .day, value: offset, to: today) ?? today
            return HoverWheelOption(value: offset, title: NewTaskRules.dueDateTitle(date, now: now, calendar: calendar))
        }
    }

    private var listMenu: some View {
        HStack(spacing: 6) {
            // Menus drop shapes from their labels, so the list's color sits beside it.
            Circle().fill(listColor(controller.draft.listID)).frame(width: 8, height: 8).accessibilityHidden(true)
            Menu {
            ForEach(controller.lists, id: \.calendarIdentifier) { list in
                Button(list.title) { controller.draft.listID = list.calendarIdentifier }
            }
            } label: {
                Text(controller.lists.first { $0.calendarIdentifier == controller.draft.listID }?.title ?? "Reminders")
                    .lineLimit(1)
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .disabled(controller.lists.isEmpty)
            .accessibilityLabel("List")
        }
    }

    private func listColor(_ listID: String?) -> Color {
        listThemes.colorHex(for: listID)
            .map { ListThemeTokens(colorHex: $0, colorScheme: colorScheme).accent } ?? .primaryBlue
    }

    private var message: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                if let task = controller.lastAdded {
                    Text("Added “\(task.title)”").font(.system(size: 12, weight: .medium)).lineLimit(1)
                    Text(controller.errorMessage ?? summary(of: task))
                        .font(.system(size: 11))
                        .foregroundColor(controller.errorMessage == nil ? .textSecondary : .primaryRed)
                        .fixedSize(horizontal: false, vertical: true)
                } else if let error = controller.errorMessage {
                    Text(error).font(.system(size: 11)).foregroundColor(.primaryRed)
                }
            }
            Spacer(minLength: 0)
            if controller.lastAdded != nil {
                Button("Undo", action: controller.undo).buttonStyle(.plain).foregroundColor(.primaryBlue)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .onHover(perform: controller.messageHoverChanged)
        .accessibilityElement(children: .contain)
    }

    private func summary(of task: TaskItem) -> String {
        let list = task.reminderListName ?? "Reminders"
        let due = task.dueDate.map { "Due " + NewTaskRules.dueDateTitle($0, now: controller.now(), calendar: controller.calendar) }
            ?? "No due date"
        return "\(list) · \(due) · " + (task.priorityAssessment == nil ? "Not rated" : "Rated")
    }

    private func focusTitle() {
        DispatchQueue.main.async { titleFocused = true }
    }
}
