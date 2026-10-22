import SwiftUI

struct DailyPlanView: View {
    let initialToday: [TaskItem]
    let initialLater: [TaskItem]
    let onConfirm: ([TaskItem]) -> Void
    let onClose: () -> Void
    @ObservedObject private var store = LongTermStore.shared
    @ObservedObject private var sync = ReminderSyncEngine.shared
    @ObservedObject private var health = AppHealthState.shared
    @ObservedObject private var manager = DailyPlanManager.shared
    @State private var day = Calendar.autoupdatingCurrent.startOfDay(for: Date())
    @State private var now = Date()
    @State private var blocks: [DailyPlanBlock]
    @State private var editing: DailyPlanBlock?
    @State private var status: String?
    @State private var showCustomRange = false
    @State private var showMoreTasks = true
    @AppStorage("dailyPlan.deadlineDays") private var days = 3
    @AppStorage("dailyPlan.deadlineUseDate") private var useDate = false
    @State private var throughDate = Calendar.current.date(byAdding: .day, value: 7, to: Date()) ?? Date()
    private let calendar = Calendar.autoupdatingCurrent

    init(initialToday: [TaskItem], initialLater: [TaskItem], onConfirm: @escaping ([TaskItem]) -> Void, onClose: @escaping () -> Void) {
        self.initialToday = initialToday; self.initialLater = initialLater
        self.onConfirm = onConfirm; self.onClose = onClose
        _blocks = State(initialValue: DailyPlanManager.shared.calendarBlocks(on: Date()))
    }

    private var tasks: [TaskItem] {
        health.hasReminderSnapshot ? sync.planningTasks : initialToday + initialLater
    }
    private var context: DailyPlanCalendarContext { DailyPlanCalendarContext(on: day) }
    private var unplanned: [TaskItem] { tasks.filter { task in !task.isCompleted && !blocks.contains { $0.taskID == task.id } } }
    private var cutoff: Date { DeadlineColumnRules.cutoff(for: useDate ? .through(throughDate, hasTime: false) : .nextDays(days), now: now, calendar: calendar) }
    private var deadlines: (overdue: [TaskItem], upcoming: [TaskItem]) { DeadlineColumnRules.tasks(unplanned, through: cutoff, now: now, calendar: calendar) }
    private var moreTasks: [TaskItem] { unplanned.filter { task in
        task.hierarchy?.parentID == nil && (task.dueDate == nil || (DeadlineColumnRules.deadline(for: task, calendar: calendar).map { $0 > cutoff } ?? false))
    } }

    var body: some View {
        VStack(spacing: 20) {
            HStack {
                VStack(alignment: .leading, spacing: 5) {
                    Text("Plan Today").font(.system(size: 34, weight: .bold))
                    Text("Drag a task to any time. Availability guides automatic reminders.").font(.system(size: 14)).foregroundColor(.textSecondary)
                }
                Spacer()
                Button(action: onClose) { Image(systemName: "xmark.circle.fill").font(.system(size: 22)).foregroundColor(.textSecondary) }.buttonStyle(.plain)
            }
            GeometryReader { geometry in
                let unit = max(200, (geometry.size.width - 50) / 3.5)
                HStack(alignment: .top, spacing: 16) {
                    todayColumn.frame(width: unit * 1.5)
                    Divider()
                    deadlineColumn(title: "Upcoming Deadlines", values: deadlines.upcoming, overdue: false).frame(maxWidth: .infinity)
                    Divider()
                    deadlineColumn(title: "Overdue Tasks", values: deadlines.overdue, overdue: true).frame(maxWidth: .infinity)
                }
            }
            HStack {
                Text(status ?? "Drag a task onto the timeline. Move it or drag its bottom edge to change duration.").font(.system(size: 12)).foregroundColor(status == nil ? .textSecondary : .primaryOrange).lineLimit(2)
                Spacer()
                Button("Confirm Today's Plan", action: confirm)
                    .buttonStyle(PrimaryButtonStyle(color: .primaryBlue))
                    .disabled(!health.canUseLocalData || !health.hasReminderSnapshot || !calendar.isDate(day, inSameDayAs: now))
            }
        }
        .padding(28).solidPanelStyle(cornerRadius: 18, borderWidth: 2)
        .sheet(item: $editing) { block in
            if let task = tasks.first(where: { $0.id == block.taskID }) {
                DailyPlanBlockEditor(task: task, block: block, isExisting: blocks.contains { $0.taskID == block.taskID }, onSave: place, onRemove: { blocks.removeAll { $0.taskID == block.taskID }; editing = nil }, onClose: { editing = nil })
            }
        }
        .onReceive(Timer.publish(every: 30, on: .main, in: .common).autoconnect()) { now = $0 }
        .onReceive(manager.$calendarRevision) { _ in
            for i in blocks.indices {
                if let saved = manager.scheduledBlock(for: blocks[i].taskID), saved.startDate == blocks[i].startDate, saved.durationMinutes == blocks[i].durationMinutes { blocks[i] = saved }
            }
        }
    }

    private var todayColumn: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack { Text("Today").font(.system(size: 20, weight: .bold)); Spacer(); Text("\(blocks.count) tasks · \(blocks.reduce(0) { $0 + $1.durationMinutes }) min").captionStyle() }
            if !moreTasks.isEmpty {
                DisclosureGroup("More tasks · No deadline or due later", isExpanded: $showMoreTasks) {
                    ScrollView(.horizontal) {
                        HStack { ForEach(moreTasks) { task in
                            VStack(alignment: .leading, spacing: 4) {
                                draggableTask(task)
                                if !task.steps.isEmpty {
                                    DisclosureGroup(task.stepSummary) {
                                        ForEach(task.steps.filter { !$0.isCompleted }) { step in draggableTask(step) }
                                    }.font(.system(size: 10))
                                }
                            }.padding(6).listThemeSurface(.outer, radius: 6).listTheme(task.reminderListIdentifier)
                                .help("Drag to any time on the timeline")
                                .onDrag { NSItemProvider(object: ("taskreminder-plan:" + task.id) as NSString) }
                                .contextMenu { Button("Choose time…") { editTime(task) } }
                                .accessibilityAction(named: Text("Choose time")) { editTime(task) }
                        } }
                    }.frame(maxHeight: 110)
                }.font(.system(size: 11)).foregroundColor(.textSecondary)
            }
            DailyPlanCalendarView(day: day, context: context, blocks: blocks, onPlace: { id, start in
                if let task = tasks.first(where: { $0.id == id }) { _ = place(DailyPlanBlock(task: task, startDate: start, durationMinutes: normalizedDuration(task.durationMinutes))) }
            }, onEdit: { editing = $0 }, onChange: change, onRemove: { value in blocks.removeAll { $0.taskID == value.taskID } })
        }.frame(maxHeight: .infinity)
    }

    private func deadlineColumn(title: String, values: [TaskItem], overdue: Bool) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack { Text(title).font(.system(size: 20, weight: .bold)); Spacer(); Text("\(values.count)").captionStyle().foregroundColor(overdue ? .primaryRed : .textSecondary) }
            if !overdue {
                HStack(spacing: 4) {
                    Button("3 days") { days = 3; useDate = false }
                    Button("5 days") { days = 5; useDate = false }
                    Button("Custom…") { showCustomRange = true }
                        .popover(isPresented: $showCustomRange) {
                            VStack(alignment: .leading, spacing: 12) {
                                Toggle("Through a date", isOn: $useDate)
                                HStack {
                                    Text(useDate ? "Through" : "Days ahead")
                                    Spacer()
                                    if useDate {
                                        CompactHoverDateWheel(date: $throughDate, minimumDate: day,
                                            accessibilityLabel: "Deadline range end date")
                                    } else {
                                        CompactHoverWheelPicker(selection: $days,
                                            options: (1...365).map { HoverWheelOption(value: $0, title: "\($0) days") },
                                            compactWidth: 86, accessibilityLabel: "Deadline days ahead")
                                    }
                                }
                                .zIndex(200)
                                Button("Done") { showCustomRange = false }
                            }.padding(16).frame(width: 280)
                        }
                }.buttonStyle(.bordered).font(.system(size: 11))
                Text("Through \(cutoff.formatted(date: .abbreviated, time: .omitted)) · End of day").captionStyle()
            } else { Text("Past their deadline · Oldest first").captionStyle() }
            ScrollView {
                LazyVStack(spacing: 9) {
                    if values.isEmpty { Text(overdue ? "No overdue tasks." : "No deadlines in this range.").captionStyle().padding(.vertical, 20) }
                    ForEach(values) { task in
                        VStack(alignment: .leading, spacing: 7) {
                            Text(task.title).font(.system(size: 13, weight: .semibold)).lineLimit(2)
                            if let parent = task.hierarchy?.parentTitle, task.hierarchy?.parentID != nil {
                                Text("↳ \(parent)").captionStyle()
                            } else if !task.steps.isEmpty {
                                DisclosureGroup(task.stepSummary) {
                                    ForEach(task.steps.filter { !$0.isCompleted }) { step in draggableTask(step) }
                                }.font(.system(size: 11))
                            }
                            Text("\(TaskRanker.shared.reminderTier(for: task).displayName) · \(task.reminderListName ?? task.category.displayName) · D\(task.difficulty)").captionStyle()
                            if let due = task.dueDate { Text("Due \(due.formatted(date: .abbreviated, time: task.dueDateHasTime ? .shortened : .omitted))").captionStyle().foregroundColor(overdue ? .primaryRed : .textSecondary) }
                            HStack { Text("\(task.durationMinutes) min estimated").captionStyle(); Spacer(); Image(systemName: "hand.draw").foregroundColor(.textSecondary) }
                        }.padding(12).listThemeSurface(.outer, radius: 10).listTheme(task.reminderListIdentifier)
                            .contentShape(Rectangle())
                            .help("Drag to any time on the timeline")
                            .onDrag { NSItemProvider(object: ("taskreminder-plan:" + task.id) as NSString) }
                            .contextMenu { Button("Choose time…") { editTime(task) } }
                            .accessibilityAction(named: Text("Choose time")) { editTime(task) }
                    }
                }
            }
        }.frame(maxHeight: .infinity)
    }

    private func normalizedDuration(_ minutes: Int) -> Int { min(240, max(15, DailyPlanRules.snappedMinutes(Double(minutes)))) }
    private func draggableTask(_ task: TaskItem) -> some View {
        Text(task.title).font(.system(size: 11)).lineLimit(2).padding(.vertical, 4)
            .contentShape(Rectangle())
            .onDrag { NSItemProvider(object: ("taskreminder-plan:" + task.id) as NSString) }
            .contextMenu { Button("Choose time…") { editTime(task) } }
            .accessibilityAction(named: Text("Choose time")) { editTime(task) }
    }
    private func editTime(_ task: TaskItem) {
        let start = Date(timeIntervalSinceReferenceDate: ceil(now.timeIntervalSinceReferenceDate / 900) * 900)
        editing = DailyPlanBlock(task: task, startDate: start, durationMinutes: normalizedDuration(task.durationMinutes))
    }
    private func place(_ value: DailyPlanBlock) -> String? {
        guard let task = tasks.first(where: { $0.id == value.taskID }) else { return "This task is no longer available." }
        if let old = blocks.first(where: { $0.taskID == value.taskID }), old.state == .started { return "Finish or end the focus session before moving this task." }
        let error = DailyPlanRules.validation(value, task: task, on: day, calendar: calendar)
        if let error { status = error; return error }
        let resizingCurrent = blocks.contains { $0.taskID == value.taskID && $0.startDate == value.startDate && $0.state == .pending && $0.endDate > now && value.endDate > now }
        guard value.startDate >= now || blocks.contains(value) || resizingCurrent else { status = "Choose a future start time."; return status }
        var draft = value
        if let old = blocks.first(where: { $0.taskID == value.taskID }), old.startDate != value.startDate || old.durationMinutes != value.durationMinutes {
            draft.state = .pending; draft.lastNotifiedAt = nil; draft.snoozedUntil = nil
        }
        blocks.removeAll { $0.taskID == value.taskID }; blocks.append(draft); blocks.sort { $0.startDate < $1.startDate }
        status = "Draft changed. Confirm to activate reminders at the planned time."
        return nil
    }
    private func change(_ value: DailyPlanBlock, startDelta: Int, durationDelta: Int) {
        var changed = value
        changed.startDate = changed.startDate.addingTimeInterval(Double(startDelta) * 60)
        changed.durationMinutes += durationDelta
        _ = place(changed)
    }
    private func confirm() {
        status = manager.saveCalendarPlan(blocks, on: day, tasks: tasks)
        guard status == nil else { return }
        onConfirm(blocks.compactMap { b in tasks.first { $0.id == b.taskID } })
    }
}
