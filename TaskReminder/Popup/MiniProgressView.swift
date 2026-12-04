import SwiftUI

struct MiniProgressView: View {
    @ObservedObject var model: MiniProgressViewModel
    @ObservedObject private var listThemes = ListThemeStore.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    let onUpdateProgress: (Double) -> Bool
    let onPauseResume: () -> Bool
    let onFinishSession: (Double) -> Bool
    let onForceEnd: (Double, String) -> Bool
    let onAddNote: (String, Double) -> Bool
    let onCollapseRequested: () -> Void
    let onExpandRequested: () -> Void
    let onTimerSettings: (FocusTimerSettings) -> Bool
    let onTimerAction: (FocusTimerAction) -> Bool
    let nextTasks: () -> [TaskItem]
    let onNextTask: (String) -> Bool
    var onOpenDashboard: (() -> Void)?
    var onFocusMode: (() -> Void)?

    private enum Action { case note, update, pauseResume, finish }
    @State private var failedAction: Action?
    @State private var settingsShown = false
    @State private var historyShown = false
    @State private var choosingNext = false
    @State private var selectedNextID: String?
    @State private var customBreakMinutes: Int?
    @State private var preciseEditing = false
    @State private var exactWork = 25
    @State private var exactBreak = 5
    @State private var exactCycles = 2
    @State private var exactError: String?

    private var item: MiniProgressItem { model.item }
    private var clock: FocusTimerState? { item.focusTimer }
    private var currentProgress: Double { model.draftProgress ?? item.progress }
    private var taskAccent: Color? {
        guard item.type == .task, let hex = listThemes.colorHex(for: item.reminderListIdentifier) else { return nil }
        return ListThemeTokens(colorHex: hex, colorScheme: colorScheme).accent
    }
    private var phaseColor: Color {
        if clock?.phase.isRunning == false { return .primaryRed }
        if item.isPaused { return .primaryOrange }
        return clock?.phase == .rest ? .primaryGreen : (taskAccent ?? .primaryBlue)
    }

    var body: some View {
        Group {
            if let onOpenDashboard {
                VStack(alignment: .trailing, spacing: MiniProgressLayout.companionPanelSpacing) {
                    if !model.isCompact { fullSession }
                    DesktopCompanionPill(onOpenDashboard: onOpenDashboard) { compactControls }
                }
                .padding(MiniProgressLayout.companionInset)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
            } else if model.isCompact {
                compactControls.solidPanelStyle(cornerRadius: 10, borderWidth: 0.5)
            } else {
                fullSession
            }
        }
        .onExitCommand(perform: onCollapseRequested)
        .onChange(of: clock?.phase) { phase in
            if phase != .restComplete { customBreakMinutes = nil }
        }
    }

    private var fullSession: some View {
        VStack(spacing: 7) {
            header
            if historyShown {
                history
            } else if settingsShown {
                settings
            } else if choosingNext {
                nextTaskSelection
            } else if let clock, !clock.phase.isRunning {
                phaseComplete(clock)
            } else {
                runningSession
            }
        }
        .padding(12)
        .frame(width: MiniProgressLayout.expandedSize.width, height: MiniProgressLayout.expandedSize.height)
        .solidPanelStyle(cornerRadius: CornerRadius.card, borderWidth: 0.5, castsShadow: onOpenDashboard == nil)
        .overlay(alignment: .bottom) {
            if clock?.phase.isRunning != false || historyShown || settingsShown || choosingNext {
                errorNotice.padding(.horizontal, 12).padding(.bottom, 46)
            }
        }
    }

    private var taskMarker: some View {
        Capsule().fill(taskAccent ?? Color.secondary.opacity(0.45))
            .frame(width: 3, height: 12).accessibilityHidden(true)
    }

    private var compactStatus: String? {
        if model.saveError != nil { return "Save failed" }
        if let clock, !clock.phase.isRunning { return clock.phase.title }
        if item.isPaused { return "Paused" }
        if clock?.phase == .rest { return "Break" }
        if model.hasDraft { return "Unsaved" }
        return nil
    }

    private var compactControls: some View {
        HStack(spacing: 6) {
            Button(action: model.isCompact ? onExpandRequested : onCollapseRequested) {
                HStack(spacing: 6) {
                    taskMarker
                    Text(item.title).lineLimit(1).truncationMode(.tail)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if let compactStatus {
                        Text(compactStatus).font(.system(size: 10))
                            .foregroundColor(model.saveError != nil || clock?.phase.isRunning == false ? .primaryRed : .secondary)
                            .fixedSize()
                    }
                    Text(formatTime(clock?.remaining ?? item.elapsedTime))
                        .font(.system(size: 17, weight: .medium, design: .monospaced)).fixedSize()
                }
                .frame(minHeight: 30)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help([item.title, compactStatus, model.isCompact ? "Open session details" : "Collapse to timer strip"].compactMap { $0 }.joined(separator: " · "))
            .accessibilityLabel(model.isCompact ? "Open session details for \(item.title)" : "Collapse to timer strip")
            .accessibilityValue("\(compactStatus ?? (clock == nil ? "Elapsed" : "Focus")), \(formatTime(clock?.remaining ?? item.elapsedTime))")
            .accessibilityIdentifier("focus-expand-panel")

            if clock?.phase.isRunning != false {
                iconButton(item.isPaused ? "play.fill" : "pause.fill", label: item.isPaused ? "Resume timer" : "Pause timer",
                           identifier: "focus-compact-pause") { perform(.pauseResume) }
            }
            if let onFocusMode {
                iconButton("arrow.up.left.and.arrow.down.right", label: "Focus mode: show the timer full screen",
                           identifier: "focus-mode-enter", action: onFocusMode)
            }
            if model.isCompact {
                iconButton("arrow.down.right.and.arrow.up.left", label: "Collapse to timer ring",
                           identifier: "focus-collapse-ring", action: onCollapseRequested)
            }
        }
        .font(.system(size: 12))
        .padding(.horizontal, 10)
        .frame(width: MiniProgressLayout.compactSize.width, height: MiniProgressLayout.compactSize.height)
        .overlay(alignment: .bottom) {
            if let clock {
                phaseProgress(clock).padding(.horizontal, 10).padding(.bottom, 2)
                    .allowsHitTesting(false).accessibilityHidden(true)
            }
        }
    }

    private func iconButton(_ symbol: String, label: String, identifier: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 12))
                .frame(width: 28, height: 28).contentShape(Rectangle())
        }
        .buttonStyle(.plain).help(label).accessibilityLabel(label).accessibilityIdentifier(identifier)
    }

    private func phaseProgress(_ clock: FocusTimerState) -> some View {
        ProgressView(value: clock.phaseProgress).controlSize(.mini)
            .tint(phaseColor).accessibilityLabel("Phase time progress")
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 6) {
            taskMarker.padding(.top, 4)
            Text(item.title)
                .font(.system(size: 13, weight: .semibold))
                .lineLimit(2).help(item.title)
                .frame(maxWidth: .infinity, alignment: .leading)
            Menu {
                if item.type == .task {
                    Button("Timer settings") { settingsShown = true; preciseEditing = false }
                    Button("Edit exact timer values…") {
                        exactWork = model.timerSettings.workMinutes
                        exactBreak = model.timerSettings.breakMinutes
                        exactCycles = model.timerSettings.cyclesBeforeSwitch ?? 2
                        preciseEditing = true; settingsShown = true
                    }
                    Button("Reset to 25 / 5") { changeSettings { $0.workMinutes = 25; $0.breakMinutes = 5 } }
                }
                Button("Session history") { historyShown = true }
                Divider()
                Button("Force End Session…", role: .destructive) { _ = onForceEnd(currentProgress, model.draftNote) }
            } label: { Image(systemName: "ellipsis.circle") }
            .menuStyle(.borderlessButton).fixedSize().accessibilityLabel("Session actions")
            iconButton("arrow.down.right.and.arrow.up.left", label: "Collapse to timer strip",
                       identifier: "focus-collapse-strip", action: onCollapseRequested)
        }
        .frame(minHeight: 24)
    }

    private var modePicker: some View {
        Picker("Timer mode", selection: Binding(get: { model.timerSettings.mode }, set: { mode in
            changeSettings { $0.mode = mode }
        })) {
            ForEach(FocusTimerMode.allCases, id: \.self) { Text($0.title).tag($0) }
        }.labelsHidden().pickerStyle(.segmented)
    }

    private var durations: some View {
        HStack(spacing: 6) {
            Text("Work").foregroundColor(.textSecondary)
            CompactHoverDurationWheel(totalMinutes: settingBinding(\.workMinutes), minimumMinutes: 1,
                                      maximumMinutes: FocusTimerSettings.maximumWorkMinutes, compactWidth: 80, labelStyle: .duration,
                                      accessibilityLabel: "Work duration", panelAlignment: .leading)
            Spacer(minLength: 4)
            Text("Break").foregroundColor(.textSecondary)
            CompactHoverDurationWheel(totalMinutes: settingBinding(\.breakMinutes), minimumMinutes: 1,
                                      maximumMinutes: FocusTimerSettings.breakMinutesRange.upperBound,
                                      compactWidth: 80, labelStyle: .duration,
                                      accessibilityLabel: "Break duration", panelAlignment: .trailing)
        }
        .font(.system(size: 11))
        .accessibilityHint("Changes apply to the next phase. Exact editing is in Session actions.")
        .zIndex(200)
    }

    private var runningSession: some View {
        Group {
            if item.type == .task { modePicker }
            if clock != nil { durations }
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text(item.isPaused ? "PAUSED" : (clock?.phase.title.uppercased() ?? "ELAPSED"))
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundColor(item.isPaused || clock?.phase == .rest ? phaseColor : .textSecondary)
                    if let clock {
                        Text("Cycle \(clock.currentCycle)" +
                             (clock.settings.cyclesBeforeSwitch.map { " / \($0)" } ?? ""))
                            .font(.system(size: 11)).foregroundColor(.textSecondary)
                    }
                }
                Spacer()
                Text(formatTime(clock?.remaining ?? item.elapsedTime))
                    .font(.system(size: 32, weight: .regular, design: .monospaced)).monospacedDigit()
            }
            .frame(maxHeight: .infinity, alignment: .center)
            if let clock { phaseProgress(clock) }
            HStack {
                if let clock {
                    Button(clock.settings.cyclesBeforeSwitch.map { "Next task after \($0) cycles" } ?? "Stay on this task") {
                        settingsShown = true
                    }.buttonStyle(.plain).foregroundColor(.textSecondary)
                }
                Spacer()
                Text("\(formatTime(item.elapsedTime)) worked").monospacedDigit()
            }.font(.system(size: 10)).foregroundColor(.textSecondary)
            HStack(spacing: 6) {
                Text("Progress")
                Slider(value: Binding(get: { currentProgress }, set: { model.draftProgress = $0 }), in: 0...1)
                    .accessibilityLabel("Task progress")
                Text("\(Int(currentProgress * 100))%").monospacedDigit().frame(width: 32)
            }.font(.system(size: 11))
            TextField("Add a note…", text: $model.draftNote)
                .textFieldStyle(.roundedBorder).font(.system(size: 12))
                .accessibilityIdentifier(TextInputIdentifier.miniProgressNote.rawValue)
                .onSubmit { perform(.note) }
            HStack(spacing: 6) {
                compactButton(item.isPaused ? "Resume" : "Pause") { perform(.pauseResume) }
                compactButton(currentProgress >= 1 ? "Complete" : "Save progress", primary: true) { perform(.update) }
                if clock?.phase == .rest {
                    compactButton("Skip break") { _ = onTimerAction(.skipBreak) }
                } else {
                    compactButton("End session") { perform(.finish) }.disabled(currentProgress >= 1)
                }
            }
        }
    }

    private func phaseComplete(_ clock: FocusTimerState) -> some View {
        VStack(spacing: 9) {
            HStack(spacing: 10) {
                Image(systemName: "bell.badge.fill")
                    .modifier(TimerBellShake(alertID: clock.alertID))
                    .scaleEffect(reduceMotion ? 1 : 1.28)
                Text(clock.phase.title)
            }
            .font(.system(size: 16, weight: .semibold)).foregroundColor(.primaryRed)
            Group {
                if model.saveError == nil {
                    Text("00:00").font(.system(size: 36, design: .monospaced))
                } else {
                    errorNotice
                }
            }.frame(maxHeight: .infinity)
            if clock.phase == .workComplete {
                Text("Take a break when you are ready.").font(.caption).foregroundColor(.textSecondary)
                compactButton("Start \(clock.settings.breakMinutes)-min Break", primary: true) {
                    _ = onTimerAction(.startBreak)
                }
                HStack {
                    compactButton("Keep working") { _ = onTimerAction(.keepWorking) }
                    compactButton("Complete task") {
                        if commitDraftNote() { _ = onUpdateProgress(1) }
                    }
                }
            } else {
                Text("\(clock.completedCycles) cycle(s) completed").font(.caption).foregroundColor(.textSecondary)
                continueBreakControl
                compactButton(clock.shouldChooseNextTask ? "Choose next task" : "Start next focus", primary: true) {
                    if clock.shouldChooseNextTask { selectedNextID = nil; choosingNext = true }
                    else { _ = onTimerAction(.continueTask) }
                }
                HStack {
                    compactButton("Continue current") { _ = onTimerAction(.continueTask) }
                    compactButton("End session") { perform(.finish) }
                }
            }
        }
    }

    @ViewBuilder private var continueBreakControl: some View {
        if let minutes = customBreakMinutes {
            HStack(spacing: 6) {
                CompactHoverWheelPicker(
                    selection: Binding(get: { customBreakMinutes ?? minutes }, set: { customBreakMinutes = $0 }),
                    options: FocusTimerSettings.breakMinutesRange.map { HoverWheelOption(value: $0, title: "\($0) min") },
                    compactWidth: 65, showsAdjustmentPanel: false, accessibilityLabel: "Extra break duration"
                )
                compactButton("Continue break") { continueBreak(minutes: minutes) }
                    .accessibilityIdentifier("focus-start-custom-break")
                Button("Cancel") { customBreakMinutes = nil }.controlSize(.small)
            }
        } else {
            Menu("Continue break") {
                Button("5 minutes") { continueBreak(minutes: 5) }
                Button("10 minutes") { continueBreak(minutes: 10) }
                Button("Custom…") { customBreakMinutes = 5 }
            }
            .controlSize(.small)
            .fixedSize()
            .accessibilityIdentifier("focus-continue-break")
        }
    }

    private func continueBreak(minutes: Int) {
        _ = onTimerAction(.continueBreak(minutes: minutes))
    }

    private var settings: some View {
        VStack(spacing: 10) {
            modePicker
            if model.timerSettings.mode == .pomodoro {
            if preciseEditing {
                HStack {
                    Text("Work")
                    TextField("Minutes", value: $exactWork, format: .number).accessibilityLabel("Exact work minutes")
                    Text("Break")
                    TextField("Minutes", value: $exactBreak, format: .number).accessibilityLabel("Exact break minutes")
                }.textFieldStyle(.roundedBorder)
            } else { durations }
            Picker("Task", selection: Binding(get: { model.timerSettings.cyclesBeforeSwitch != nil }, set: { rotate in
                guard rotate != (model.timerSettings.cyclesBeforeSwitch != nil) else { return }
                changeSettings { $0.cyclesBeforeSwitch = rotate ? 2 : nil }
            })) {
                Text("Stay until complete").tag(false)
                Text("Rotate tasks").tag(true)
            }.pickerStyle(.menu)
            if let cycles = model.timerSettings.cyclesBeforeSwitch {
                HStack {
                    Text("After")
                    if preciseEditing {
                        TextField("Cycles", value: $exactCycles, format: .number).accessibilityLabel("Exact cycles before switching")
                    } else {
                        CompactHoverWheelPicker(selection: Binding(get: { cycles }, set: { count in
                            changeSettings { $0.cyclesBeforeSwitch = count }
                        }), options: (1...99).map { HoverWheelOption(value: $0, title: "\($0) ×") },
                        compactWidth: 86, accessibilityLabel: "Cycles before switching", panelAlignment: .trailing)
                    }
                }.zIndex(100)
            }
            Text("One cycle = work + break.\nDuration changes apply to the next phase.")
                .font(.system(size: 11)).foregroundColor(.textSecondary)
            } else {
                Text("Tracks elapsed work time. Pause or finish any time.")
                    .font(.system(size: 11)).foregroundColor(.textSecondary)
            }
            if let exactError { Text(exactError).font(.caption).foregroundColor(.primaryRed) }
            Spacer(minLength: 0)
            compactButton(preciseEditing ? "Apply" : "Back", primary: true) {
                if preciseEditing {
                    guard (1...FocusTimerSettings.maximumWorkMinutes).contains(exactWork),
                          FocusTimerSettings.breakMinutesRange.contains(exactBreak),
                          (1...99).contains(exactCycles) else { exactError = "Enter valid whole minutes and cycles."; return }
                    var value = model.timerSettings
                    value.workMinutes = exactWork; value.breakMinutes = exactBreak
                    if value.cyclesBeforeSwitch != nil { value.cyclesBeforeSwitch = exactCycles }
                    guard onTimerSettings(value) else { return }
                }
                exactError = nil; preciseEditing = false; settingsShown = false
            }
        }.font(.system(size: 12))
    }

    private var nextTaskSelection: some View {
        let tasks = nextTasks()
        let selected = selectedNextID ?? tasks.first?.id
        return VStack(spacing: 6) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Next task").font(.system(size: 14, weight: .semibold))
                    Text("5-day deadlines · Importance + urgency").font(.system(size: 10)).foregroundColor(.textSecondary)
                }
                Spacer()
                Button("Back") { choosingNext = false }.buttonStyle(.plain)
            }
            if tasks.isEmpty {
                Spacer()
                Text("No other tasks due in the next 5 days.").font(.caption).foregroundColor(.textSecondary)
                Spacer()
            } else {
                ScrollView {
                    VStack(spacing: 4) {
                        ForEach(Array(tasks.enumerated()), id: \.element.id) { index, task in
                            Button { selectedNextID = task.id } label: {
                                VStack(alignment: .leading, spacing: 3) {
                                    HStack {
                                        Text(task.title).font(.system(size: 12, weight: .medium)).lineLimit(2)
                                        Spacer(minLength: 2)
                                        if index == 0 { Text("Recommended").font(.system(size: 9)).foregroundColor(.primaryBlue) }
                                        if selected == task.id { Image(systemName: "checkmark").foregroundColor(.primaryBlue) }
                                    }
                                    Text(task.dueDate.map { $0.formatted(date: .abbreviated, time: task.dueDateHasTime ? .shortened : .omitted) } ?? "")
                                        .font(.system(size: 10)).foregroundColor(.textSecondary)
                                    Text(recommendationReason(task))
                                        .font(.system(size: 10)).foregroundColor(.textSecondary)
                                }
                                .padding(7).frame(maxWidth: .infinity, alignment: .leading)
                                .background(selected == task.id ? Color.primaryBlue.opacity(0.12) : Color.clear)
                                .cornerRadius(7).contentShape(Rectangle())
                            }.buttonStyle(.plain).help(task.title)
                        }
                    }
                }
            }
            HStack {
                compactButton("Continue current") { choosingNext = false; _ = onTimerAction(.continueTask) }
                if tasks.isEmpty { compactButton("End session") { perform(.finish) } }
                else {
                    compactButton(model.saveError == nil ? "Start focus" : "Retry & start", primary: true) {
                        if let selected { _ = onNextTask(selected) }
                    }.disabled(!tasks.contains { $0.id == selected })
                }
            }
        }
    }

    private var history: some View {
        VStack {
            ScrollView {
                ForEach(item.sessions) { session in
                    HStack(alignment: .top) {
                        Text(session.startTime, style: .time)
                        Text(session.note).frame(maxWidth: .infinity, alignment: .leading)
                    }.font(.system(size: 11)).padding(.vertical, 3)
                }
            }
            compactButton("Back") { historyShown = false }
        }
    }

    @ViewBuilder private var errorNotice: some View {
        if let error = model.saveError {
            VStack(alignment: .leading, spacing: 4) {
                Text(error).font(.system(size: 11)).lineLimit(3)
                if let failedAction { Button("Retry") { perform(failedAction) } }
            }.foregroundColor(.primaryRed).padding(8).background(Color.cardBackground).cornerRadius(8)
        }
    }

    private func compactButton(_ title: String, primary: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 11, weight: .medium))
                .frame(maxWidth: .infinity, minHeight: 27)
                .contentShape(Rectangle())
        }
            .buttonStyle(.plain)
            .foregroundColor(.textPrimary)
            .background(Color.primary.opacity(primary ? 0.12 : 0.06))
            .cornerRadius(6)
    }

    private func recommendationReason(_ task: TaskItem) -> String {
        guard let assessment = task.priorityAssessment else { return "Not rated · \(task.priority.displayName) priority" }
        return PriorityAssessment(importance: assessment.importance,
                                  urgency: TaskRanker.shared.effectiveUrgency(for: task)).summary
    }

    private func settingBinding(_ key: WritableKeyPath<FocusTimerSettings, Int>) -> Binding<Int> {
        Binding(get: { model.timerSettings[keyPath: key] }, set: { value in changeSettings { $0[keyPath: key] = value } })
    }

    private func changeSettings(_ mutation: (inout FocusTimerSettings) -> Void) {
        var settings = model.timerSettings
        mutation(&settings)
        // Native Pickers can write their current selection back while updating the view.
        // A refresh must not become a durable timer edit and publish another refresh.
        let normalized = settings.normalized
        guard normalized != model.timerSettings.normalized else { return }
        _ = onTimerSettings(normalized)
    }

    private func commitDraftNote() -> Bool {
        let note = model.draftNote.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !note.isEmpty else { return true }
        guard onAddNote(note, currentProgress) else { return false }
        model.draftNote = ""
        return true
    }

    private func perform(_ action: Action) {
        let saved: Bool
        switch action {
        case .note: saved = commitDraftNote()
        case .pauseResume: saved = onPauseResume()
        case .update:
            saved = commitDraftNote() && onUpdateProgress(currentProgress)
            if saved { model.draftProgress = nil }
        case .finish: saved = commitDraftNote() && onFinishSession(currentProgress)
        }
        failedAction = saved ? nil : action
    }

    func formatTime(_ time: TimeInterval) -> String { MiniProgressPetState.formatTime(time) }
    var isOvertime: Bool { item.elapsedTime > TimeInterval(item.estimatedMinutes * 60) }
}

extension ProgressSession: Identifiable {
    var id: Double { startTime.timeIntervalSince1970 }
}
