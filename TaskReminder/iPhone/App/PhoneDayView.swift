#if os(iOS)
import SwiftUI

struct PhoneDayView: View {
    @ObservedObject var store: PhoneStore
    let openPermissionSetup: () -> Void
    @Binding var taskToSchedule: String?
    @State private var date = Date()
    @State private var drawer = false
    @State private var precise: LocalPhonePlan?
    @State private var settings = false
    @State private var selectedTask: PhoneTask?
    @State private var pinnedTaskID: String?
    @State private var leadingDrawerTaskID: String?
    @State private var canvas: CGRect = .zero
    @State private var viewport: CGRect = .zero
    @GestureState private var drag: DragPreview?
    private let scale: CGFloat = 0.95
    private let gutter: CGFloat = 56

    private enum DragSource: Equatable {
        case task(PhoneTask)
        case block(LocalPhonePlan, resize: Bool)
    }

    private struct DragPreview: Equatable {
        let source: DragSource
        let start: Date
        let minutes: Double
    }

    private struct Tile: Identifiable {
        let id: String
        let title: String
        let range: DateInterval
        let plan: LocalPhonePlan?
    }

    private var calendar: Calendar { .autoupdatingCurrent }
    private var day: DateInterval { calendar.dateInterval(of: .day, for: date) ?? DateInterval(start: date, duration: 86400) }
    private var height: CGFloat { day.duration / 60 * scale }
    private var blocks: [LocalPhonePlan] {
        store.plans.filter { day.contains($0.time.start) && $0.time.start < day.end && $0.time.isValid(calendar: calendar) }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                dates.padding(.horizontal, 12).padding(.bottom, 5)
                if !store.remindersAccess { reminderAccess }
                if let status = store.cloudStatus ?? (store.cloudPending ? "Plan changes awaiting iCloud" : nil) {
                    Button { settings = true } label: {
                        Label(status, systemImage: "icloud")
                            .font(.caption).foregroundStyle(.secondary)
                            .padding(.horizontal, 12).padding(.vertical, 5)
                    }
                    .buttonStyle(.plain)
                }
                timeline
                if selectedTask != nil {
                    HStack {
                        Text("Choose a time on the timeline").font(.footnote)
                        Spacer()
                        Button("Cancel") { selectedTask = nil }
                    }
                    .padding(.horizontal, 16)
                }
                if drawer { taskDrawer }
                if store.undoChange != nil {
                    HStack {
                        Spacer()
                        Button("Undo") { store.perform { try store.undo() } }.font(.footnote)
                    }
                    .padding(.horizontal, 16).padding(.vertical, 5)
                }
            }
            .background(.thinMaterial)
            .navigationTitle(calendar.isDateInToday(date) ? "Today’s plan" : "Plan")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { settings = true } label: { Image(systemName: "ellipsis.circle") }
                        .accessibilityLabel("Plan settings")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button(drawer ? "Hide tasks" : "Schedule") {
                        drawer.toggle()
                        if !drawer { selectedTask = nil; pinnedTaskID = nil }
                    }
                    .disabled(!store.remindersAccess)
                }
            }
            .sheet(item: $precise) { item in
                PhonePlanEditor(store: store, plan: item) { day in date = day }
            }
            .sheet(isPresented: $settings) { PhoneSettingsView(store: store) }
            .onChange(of: taskToSchedule, initial: true) { _, id in
                guard let id else { return }
                taskToSchedule = nil
                guard let task = store.rootTasks.first(where: { $0.id == id && !$0.done }) else {
                    store.errorMessage = "This task is no longer available to schedule."
                    return
                }
                drawer = true
                pinnedTaskID = task.id
                leadingDrawerTaskID = task.id
                selectedTask = task
            }
        }
    }

    private var reminderAccess: some View {
        Button("Set Up Permissions", action: openPermissionSetup)
            .buttonStyle(.borderedProminent).padding(10)
    }

    private var dates: some View {
        HStack {
            Button { shift(-1) } label: {
                Image(systemName: "chevron.left").frame(width: 38, height: 44)
            }.accessibilityLabel("Previous day")
            Spacer(minLength: 3)
            DatePicker("Plan date", selection: $date, displayedComponents: .date).labelsHidden().fixedSize()
            Spacer(minLength: 3)
            Button { date = .now } label: { Text("Today").font(.subheadline) }
            Button { shift(1) } label: {
                Image(systemName: "chevron.right").frame(width: 38, height: 44)
            }.accessibilityLabel("Next day")
        }
        .buttonStyle(.plain)
    }

    private func shift(_ days: Int) {
        if let new = calendar.date(byAdding: .day, value: days, to: date) { date = new }
    }

    private var timeline: some View {
        let external = store.calendarItems(in: day)
        let allDay = external.filter(\.allDay).map(\.title) + store.tasks.compactMap { task in
            guard !task.done, let due = task.due, due.hour == nil, let date = calendar.date(from: due),
                  date >= day.start, date < day.end else { return nil }
            return task.title + " · due"
        }
        return VStack(alignment: .leading, spacing: 5) {
            if !allDay.isEmpty {
                ScrollView(.horizontal) {
                    HStack {
                        Text("All day").foregroundStyle(.secondary)
                        ForEach(Array(allDay.enumerated()), id: \.offset) { _, title in
                            Text(title).padding(.horizontal, 8).padding(.vertical, 4)
                                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 7))
                        }
                    }.font(.caption).padding(.horizontal, 10)
                }.scrollIndicators(.hidden)
            }
            ScrollViewReader { proxy in
                ScrollView {
                    GeometryReader { geometry in
                        ZStack(alignment: .topLeading) {
                            Color.clear
                            grid
                            let tileWidth = max(48, geometry.size.width - gutter - 6)
                            tiles(external, width: tileWidth)
                            deadlines
                            if let drag, canvas.width > 0 {
                                preview(drag, width: tileWidth)
                            }
                        }
                    }
                    .frame(height: height + 14)
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { canvas = $0 }
                }
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { viewport = $0 }
                .onAppear { proxy.scrollTo(firstVisibleHour, anchor: .top) }
                .onChange(of: day.start) { _, _ in
                    selectedTask = nil
                    proxy.scrollTo(firstVisibleHour, anchor: .top)
                }
                .accessibilityLabel("Day timeline")
            }
        }
    }

    private var firstVisibleHour: Int {
        let preferred = calendar.isDateInToday(date) ? max(0, Int(Date().timeIntervalSince(day.start) / 3600) - 1) : 8
        return min(preferred, blocks.map { max(0, Int($0.time.start.timeIntervalSince(day.start) / 3600)) }.min() ?? preferred)
    }

    private var grid: some View {
        VStack(spacing: 0) {
            ForEach(0..<Int((day.duration / 3600).rounded(.up)), id: \.self) { hour in
                let time = day.start.addingTimeInterval(Double(hour * 3600))
                HStack(alignment: .top, spacing: 4) {
                    Text(time, format: .dateTime.hour().minute())
                        .font(.caption2).monospacedDigit().foregroundStyle(.secondary)
                        .frame(width: gutter - 4, alignment: .trailing)
                    if let task = selectedTask {
                        Button { place(task, minute: Double(hour * 60)) } label: {
                            Rectangle().fill(.blue.opacity(0.06)).overlay(alignment: .top) { Divider() }
                        }.buttonStyle(.plain)
                            .accessibilityLabel("Place \(task.title) at \(time.formatted(date: .omitted, time: .shortened))")
                    } else {
                        Divider()
                    }
                }
                .frame(height: 60 * scale, alignment: .top)
                .id(hour)
            }
        }
    }

    @ViewBuilder private func tiles(_ events: [PhoneCalendarItem], width: CGFloat) -> some View {
        let planTiles = blocks.map { Tile(id: $0.id, title: store.task(for: $0)?.title ?? "Waiting for Apple Reminders",
                                         range: DateInterval(start: $0.time.start, end: $0.time.end), plan: $0) }
        let occurrences = events.filter { !$0.allDay }.map { Tile(id: "event-" + $0.id, title: $0.title, range: $0.range, plan: nil) }
        ForEach(layout(planTiles + occurrences), id: \.tile.id) { positioned in
            let tile = positioned.tile
            let columnWidth = width / CGFloat(positioned.count)
            let start = max(tile.range.start, day.start)
            let end = min(tile.range.end, day.end)
            let boxHeight = max(11, end.timeIntervalSince(start) / 60 * scale - 2)
            tileBody(tile, height: boxHeight)
                .frame(width: max(10, columnWidth - 3), height: boxHeight)
                .offset(x: gutter + CGFloat(positioned.column) * columnWidth, y: y(start))
                .opacity(dragged(tile.plan) ? 0.26 : 1)
        }
    }

    private func layout(_ tiles: [Tile]) -> [(tile: Tile, column: Int, count: Int)] {
        var groups: [[Tile]] = []
        var end = Date.distantPast
        for tile in tiles.sorted(by: { ($0.range.start, $0.id) < ($1.range.start, $1.id) }) {
            if tile.range.start >= end { groups.append([]); end = tile.range.end }
            end = max(end, tile.range.end)
            groups[groups.count - 1].append(tile)
        }
        return groups.flatMap { group in
            var lanes: [Date] = []
            let assignments = group.map { tile in
                if let column = lanes.firstIndex(where: { $0 <= tile.range.start }) {
                    lanes[column] = tile.range.end
                    return column
                }
                lanes.append(tile.range.end)
                return lanes.count - 1
            }
            return zip(group, assignments).map { ($0, $1, lanes.count) }
        }
    }

    @ViewBuilder private func tileBody(_ tile: Tile, height: CGFloat) -> some View {
        if let plan = tile.plan {
            let movable = !plan.finished && store.session?.blockID != plan.id
            let gripHeight = movable ? min(13, height * 0.4) : 0
            VStack(spacing: 0) {
                Button { precise = plan } label: {
                    Color.clear.frame(maxWidth: .infinity, maxHeight: .infinity)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(tile.title)
                .accessibilityValue("\(plan.time.start.formatted(date: .omitted, time: .shortened)), \(plan.time.minutes) minutes")
                .accessibilityHint(movable ? "Opens precise editing. Drag the block to move it or its bottom edge to resize it." : "Opens plan details")
                .simultaneousGesture(gesture(.block(plan, resize: false)), isEnabled: movable)
                // A sibling hit area keeps this drag out of the move gesture's view.
                if movable {
                    Color.clear
                        .overlay {
                            Capsule().fill(.blue.opacity(0.65)).frame(width: 22, height: 2)
                                .allowsHitTesting(false)
                        }
                        .frame(height: gripHeight)
                        .contentShape(Rectangle())
                        .highPriorityGesture(gesture(.block(plan, resize: true)))
                        .accessibilityHidden(true)
                }
            }
            .background { tileLabel(tile, height: height).allowsHitTesting(false).accessibilityHidden(true) }
            .modifier(PhoneTimelineTileStyle(isEvent: false))
        } else {
            tileLabel(tile, height: height)
                .modifier(PhoneTimelineTileStyle(isEvent: true))
                .allowsHitTesting(false)
        }
    }

    private func tileLabel(_ tile: Tile, height: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(tile.title).font(.caption.weight(.medium)).lineLimit(1)
            if height >= 32 {
                Text(tile.range.start, format: .dateTime.hour().minute())
                    .font(.caption2).foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 6)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }

    private var deadlines: some View {
        ForEach(store.tasks.filter { !$0.done }) { task in
            if let due = task.due, due.hour != nil, let at = calendar.date(from: due), at >= day.start, at < day.end {
                HStack(spacing: 5) {
                    Image(systemName: "flag")
                    Text(task.title).lineLimit(1)
                    Rectangle().fill(Color.orange.opacity(0.48)).frame(height: 1)
                }
                .font(.caption2).foregroundStyle(.orange)
                .padding(.leading, gutter + 3)
                .offset(y: y(at))
                .allowsHitTesting(false)
            }
        }
    }

    private var taskDrawer: some View {
        let all = store.rootTasks.filter { !$0.done }
        let tasks = all.first(where: { $0.id == pinnedTaskID }).map { pinned in
            [pinned] + all.filter { $0.id != pinned.id }
        } ?? all
        return VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text("Tasks to schedule").font(.subheadline.weight(.medium))
                Spacer()
                Text("Drag to the timeline").font(.caption).foregroundStyle(.secondary)
            }.padding(.horizontal, 14).padding(.top, 8)
            ScrollView(.horizontal) {
                LazyHStack(spacing: 6) {
                    ForEach(tasks) { task in
                        Button {
                            selectedTask = selectedTask?.id == task.id ? nil : task
                        } label: {
                            HStack(spacing: 7) {
                                Image(systemName: "line.3.horizontal").font(.caption)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(task.title).lineLimit(1)
                                    Text("\(store.details(for: task).estimate) min").font(.caption2).foregroundStyle(.secondary)
                                }
                            }
                            .font(.subheadline)
                            .frame(maxWidth: 190, minHeight: 44, alignment: .leading)
                            .padding(.horizontal, 9)
                            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
                            .overlay {
                                RoundedRectangle(cornerRadius: 10)
                                    .strokeBorder(selectedTask?.id == task.id ? Color.accentColor : .clear)
                                    .allowsHitTesting(false)
                            }
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(selectedTask?.id == task.id ? .isSelected : [])
                        .simultaneousGesture(gesture(.task(task)))
                        .accessibilityHint("Drag to schedule. Activate to choose an hour from the timeline.")
                    }
                }
                .scrollTargetLayout()
                .padding(.horizontal, 12).padding(.vertical, 5)
            }
            .scrollPosition(id: $leadingDrawerTaskID, anchor: .leading)
            .scrollIndicators(.hidden)
        }
        .background(.bar)
        .overlay(alignment: .top) { Divider() }
    }

    private func y(_ time: Date) -> CGFloat { time.timeIntervalSince(day.start) / 60 * scale }

    private func dragged(_ block: LocalPhonePlan?) -> Bool {
        if let block, case let .block(current, _) = drag?.source { return block.id == current.id }
        return false
    }

    private func preview(_ drag: DragPreview, width: CGFloat) -> some View {
        let title: String
        switch drag.source {
        case let .task(task): title = task.title
        case let .block(plan, _): title = store.task(for: plan)?.title ?? "Planned focus"
        }
        let end = drag.start.addingTimeInterval(drag.minutes * 60)
        return VStack(alignment: .leading, spacing: 2) {
            Text(title).lineLimit(1)
            Text(drag.start, format: .dateTime.hour().minute()) + Text("–") + Text(end, format: .dateTime.hour().minute())
        }
        .font(.caption.weight(.medium)).foregroundStyle(.blue)
        .padding(.horizontal, 5)
        .frame(width: width, height: max(13, drag.minutes * scale), alignment: .leading)
        .background(.blue.opacity(0.22), in: RoundedRectangle(cornerRadius: 7))
        .clipped()
        .offset(x: gutter, y: y(drag.start))
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func location(for source: DragSource, value: DragGesture.Value) -> DragPreview? {
        switch source {
        case let .task(task):
            guard abs(value.translation.height) >= abs(value.translation.width) * 0.5,
                  viewport.contains(value.location), canvas.width > 0, value.location.x >= canvas.minX + gutter else { return nil }
            let minutes = PhonePlanTime.duration(store.details(for: task).estimate)
            let offset = min(max(0, (value.location.y - canvas.minY) / scale), day.duration / 60 - Double(minutes))
            return DragPreview(source: source, start: day.start.addingTimeInterval(offset * 60), minutes: Double(minutes))
        case let .block(plan, resize):
            let translation = value.translation.height / scale
            if resize {
                let available = day.end.timeIntervalSince(plan.time.start) / 60
                let minutes = min(max(15, Double(plan.time.minutes) + translation), min(available, 240))
                return DragPreview(source: source, start: plan.time.start, minutes: minutes)
            }
            let duration = Double(plan.time.minutes) * 60
            let moved = plan.time.start.addingTimeInterval(translation * 60)
            return DragPreview(source: source, start: min(max(moved, day.start), day.end.addingTimeInterval(-duration)),
                               minutes: Double(plan.time.minutes))
        }
    }

    private func gesture(_ source: DragSource) -> some Gesture {
        DragGesture(minimumDistance: 7, coordinateSpace: .global)
            .updating($drag) { value, state, _ in state = location(for: source, value: value) }
            .onEnded { value in
                guard let preview = location(for: source, value: value) else { return }
                switch source {
                case let .task(task): place(task, minute: preview.start.timeIntervalSince(day.start) / 60)
                case let .block(plan, resize):
                    let time = resize
                        ? PhonePlanTime(start: plan.time.start, minutes: min(PhonePlanTime.duration(Int(preview.minutes.rounded())),
                                  Int(day.end.timeIntervalSince(plan.time.start) / 60)))
                        : PhonePlanTime.placing(at: preview.start.timeIntervalSince(day.start) / 60, duration: plan.time.minutes, in: day)
                    if time != plan.time { store.perform { try store.move(plan, to: time) } }
                }
            }
    }

    private func place(_ task: PhoneTask, minute: Double) {
        store.perform {
            let time = PhonePlanTime.placing(at: minute, duration: PhonePlanTime.duration(store.details(for: task).estimate), in: day)
            try store.add(task, at: time)
            selectedTask = nil
        }
    }
}

private struct PhoneTimelineTileStyle: ViewModifier {
    let isEvent: Bool

    func body(content: Content) -> some View {
        content
            .background(isEvent ? Color.secondary.opacity(0.13) : Color.blue.opacity(0.14), in: RoundedRectangle(cornerRadius: 6))
            .overlay(alignment: .leading) {
                Capsule().fill(isEvent ? Color.secondary.opacity(0.5) : .blue).frame(width: 2)
                    .allowsHitTesting(false)
            }
            .clipped()
    }
}

private struct PhonePlanEditor: View {
    @ObservedObject var store: PhoneStore
    let plan: LocalPhonePlan
    let selectDay: (Date) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var start: Date
    @State private var minutes: Int

    init(store: PhoneStore, plan: LocalPhonePlan, selectDay: @escaping (Date) -> Void) {
        self.store = store; self.plan = plan; self.selectDay = selectDay
        _start = State(initialValue: plan.time.start)
        _minutes = State(initialValue: plan.time.minutes)
    }

    private var editable: Bool { !plan.finished && store.session?.blockID != plan.id }

    var body: some View {
        NavigationStack {
            Form {
                Section { Text(store.task(for: plan)?.title ?? "Waiting for Apple Reminders") }
                Section {
                    DatePicker("Start", selection: $start)
                    Stepper("Duration · \(minutes) min", value: $minutes, in: 15...240)
                }.disabled(!editable)
                if editable {
                    Button("Open reminder") { dismiss(); store.openPlan(plan.id) }
                        .disabled(store.task(for: plan)?.done != false)
                    Button("Remove plan block", role: .destructive) {
                        store.perform { try store.delete(plan); dismiss() }
                    }
                }
            }
            .navigationTitle("Plan details").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } }
                if editable {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Save") {
                            store.perform {
                                let calendar = Calendar.autoupdatingCurrent
                                let start = calendar.dateInterval(of: .minute, for: start)?.start ?? start
                                try store.move(plan, to: PhonePlanTime(start: start, minutes: minutes))
                                selectDay(start); dismiss()
                            }
                        }
                    }
                }
            }
        }
    }
}
#endif
