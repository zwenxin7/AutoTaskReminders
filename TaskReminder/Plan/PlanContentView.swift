import SwiftUI

/// What the Plan window can ask the app to do. The live window writes through the existing stores.
struct PlanActions {
    var respread: (PlanRailRow) -> Void = { _ in }
    var setEffort: (PlanRailRow, Int) -> Void = { _, _ in }
    var newCommitment: () -> Void = {}
    var edit: (Commitment) -> Void = { _ in }
    /// Takes a commitment off the list; true also deletes its upcoming planned sessions.
    var remove: (Commitment, Bool) -> Void = { _, _ in }
    /// A session (by ID) dropped on a day.
    var move: (String, Date) -> Void = { _, _ in }
    var add: (Date, Commitment) -> Void = { _, _ in }
    var markDone: (PlanSession) -> Void = { _ in }
    var startNext: (NextUp) -> Void = { _ in }
    var delete: (PlanSession) -> Void = { _ in }
    var undoToast: (PlanToast) -> Void = { _ in }
}

private enum PlanStyle {
    static let ink = Color(hex: PlanPalette.ink)
    static let page = Color(hex: PlanPalette.page)
    static let secondary = Color(hex: PlanPalette.ink).opacity(0.58)
    static let hairline = Color(hex: PlanPalette.ink).opacity(0.10)
    static let radius: CGFloat = 18

    static func display(_ size: CGFloat) -> Font { .system(size: size, weight: .semibold, design: .serif) }
    static func digits(_ size: CGFloat, weight: Font.Weight = .regular) -> Font {
        .system(size: size, weight: weight).monospacedDigit()
    }
}

private struct PlanPanel<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        content
            .padding(18)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: PlanStyle.radius, style: .continuous).fill(Color.white))
            .shadow(color: PlanStyle.ink.opacity(0.05), radius: 6, y: 2)
    }
}

struct PlanContentView<Hours: View>: View {
    let snapshot: PlanSnapshot
    @ObservedObject var model: PlanWindowModel
    var actions: PlanActions
    @ViewBuilder var hours: () -> Hours

    private var calendar: Calendar { model.calendar }

    var body: some View {
        VStack(spacing: 14) {
            header
            if model.mode == .spread {
                ScrollViewReader { proxy in
                ScrollView(.vertical) {
                    VStack(spacing: 14) {
                        rail
                        if isThisWeek, let next = snapshot.nextUp { upNext(next) }
                        spread
                        if let session = snapshot.session(id: model.selectedSessionID) { drawer(session) }
                        footer
                    }
                    .padding(.bottom, 4)
                }
                .onAppear { reveal(model.focusedCommitmentID, proxy) }
                .onChange(of: model.focusedCommitmentID) { reveal($0, proxy) }
                }
            } else {
                // Hours has exactly one vertical scroll: the hour grid's own. The list above it gets
                // a capped height and scrolls by itself, so a long list can't squeeze the grid away.
                GeometryReader { geometry in
                    VStack(spacing: 14) {
                        ScrollView(.vertical) { rail }
                            .frame(height: PlanLayout.hoursRailHeight(available: geometry.size.height))
                        hours()
                            .clipShape(RoundedRectangle(cornerRadius: PlanStyle.radius, style: .continuous))
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .layoutPriority(1)
                    }
                }
            }
        }
        .padding(.horizontal, 22).padding(.top, 30).padding(.bottom, 18)
        .background(PlanStyle.page)
        .foregroundColor(PlanStyle.ink)
        .overlay(alignment: .bottom) { toastView }
        .environment(\.colorScheme, .light)
    }

    // MARK: Header

    private var header: some View {
        HStack(alignment: .lastTextBaseline, spacing: 14) {
            VStack(alignment: .leading, spacing: 2) {
                Text(snapshot.now.formatted(.dateTime.weekday(.wide).month(.wide).day()))
                    .font(.system(size: 12, weight: .medium)).foregroundColor(PlanStyle.secondary)
                Text(weekTitle).font(PlanStyle.display(30))
            }
            Button { model.moveWeek(-1) } label: { Image(systemName: "chevron.left") }
                .keyboardShortcut(.leftArrow, modifiers: .command).help("Previous week (⌘←)")
            Button { model.moveWeek(1) } label: { Image(systemName: "chevron.right") }
                .keyboardShortcut(.rightArrow, modifiers: .command).help("Next week (⌘→)")
            if !isThisWeek {
                Button("This week") { model.goToThisWeek() }.keyboardShortcut("t", modifiers: .command)
            }
            Spacer()
            if let error = model.error {
                Text(error).font(.system(size: 12)).foregroundColor(Color(hex: PlanPalette.short.text))
                    .lineLimit(2).frame(maxWidth: 320, alignment: .trailing)
            }
            Picker("View", selection: $model.mode) {
                ForEach(PlanDisplayMode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented).labelsHidden().frame(width: 150)
            .accessibilityIdentifier("plan-mode")
        }
        .buttonStyle(.borderless)
    }

    private var isThisWeek: Bool { calendar.isDate(snapshot.weekStart, inSameDayAs: PlanRail.trackStart(now: snapshot.now, calendar: calendar)) }

    private var weekTitle: String {
        if isThisWeek { return "This week" }
        let end = calendar.date(byAdding: .day, value: 6, to: snapshot.weekStart)!
        return "\(snapshot.weekStart.formatted(.dateTime.month(.abbreviated).day())) – \(end.formatted(.dateTime.month(.abbreviated).day()))"
    }

    // MARK: Rail

    private var rail: some View {
        PlanPanel {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("Must be done by").font(PlanStyle.display(19))
                    Spacer()
                    Button(action: actions.newCommitment) { Label("New must-be-done-by", systemImage: "plus") }
                        .buttonStyle(PlanPillStyle(text: PlanStyle.ink, fill: PlanStyle.page))
                        .accessibilityIdentifier("plan-new-commitment")
                }
                if snapshot.nextRows.isEmpty && snapshot.laterRows.isEmpty {
                    Text("Nothing has a date yet. Tasks with a due date in Reminders show here.")
                        .font(.system(size: 13)).foregroundColor(PlanStyle.secondary)
                }
                ForEach(snapshot.nextRows) { railRow($0) }
                if !snapshot.laterRows.isEmpty {
                    DisclosureGroup(isExpanded: $model.showsLater) {
                        VStack(spacing: 10) { ForEach(snapshot.laterRows) { railRow($0) } }
                            .padding(.top, 8)
                    } label: {
                        Text("Later (\(snapshot.laterRows.count))").font(.system(size: 13, weight: .semibold))
                    }
                }
            }
        }
    }

    private func railRow(_ row: PlanRailRow) -> some View {
        let focused = model.focusedCommitmentID == row.id
        return PlanRailRowView(row: row, actions: actions)
            .padding(.horizontal, 8).padding(.vertical, 4)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(focused ? Color(hex: row.colorHex).opacity(0.10) : Color.clear))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(focused ? Color(hex: row.colorHex) : Color.clear, lineWidth: 1.5))
            .padding(.horizontal, -8)
            .id(row.id)
    }

    /// Opens Later if needed and scrolls the item into view. The highlight fades after a while.
    private func reveal(_ id: String?, _ proxy: ScrollViewProxy) {
        guard let id else { return }
        if snapshot.laterRows.contains(where: { $0.id == id }) { model.showsLater = true }
        DispatchQueue.main.async { withAnimation { proxy.scrollTo(id, anchor: .center) } }
        DispatchQueue.main.asyncAfter(deadline: .now() + 6) {
            if model.focusedCommitmentID == id { model.focusedCommitmentID = nil }
        }
    }

    // MARK: Spread

    private var spread: some View {
        PlanPanel {
            HStack(alignment: .top, spacing: 10) {
                ForEach(snapshot.columns) { column in
                    PlanDayColumnView(column: column, commitments: snapshot.commitments,
                                      selection: $model.selectedSessionID, actions: actions,
                                      calendar: calendar)
                }
            }
        }
    }

    // MARK: Drawer

    private func drawer(_ session: PlanSession) -> some View {
        PlanPanel {
            HStack(spacing: 18) {
                Circle().fill(Color(hex: snapshot.commitment(for: session).map { PlanPalette.colorHex(for: $0.id) } ?? PlanPalette.neutral))
                    .frame(width: 10, height: 10)
                VStack(alignment: .leading, spacing: 3) {
                    Text(session.title).font(.system(size: 15, weight: .semibold))
                    Text("\(session.start.formatted(.dateTime.weekday(.wide).month(.abbreviated).day())) · \(session.start.formatted(date: .omitted, time: .shortened)) · \(PlanText.duration(session.minutes))")
                        .font(PlanStyle.digits(12)).foregroundColor(PlanStyle.secondary)
                }
                Spacer()
                if session.state != .done {
                    Button("Mark done") { actions.markDone(session) }
                        .buttonStyle(PlanPillStyle(text: .white, fill: PlanStyle.ink))
                }
                Button("Delete") { actions.delete(session) }
                    .buttonStyle(PlanPillStyle(text: Color(hex: PlanPalette.short.text), fill: Color(hex: PlanPalette.short.fill)))
                    .disabled(!canDelete(session))
                    .help(canDelete(session) ? "Remove this session" : "Finished sessions stay as a record")
                if let owner = snapshot.commitment(for: session) {
                    Menu("Must be done by") {
                        Button("Edit…") { actions.edit(owner) }
                        Button("Remove from list") { actions.remove(owner, false) }
                    }
                    .menuStyle(.borderlessButton).fixedSize()
                }
                Button("Close") { model.selectedSessionID = nil }
                    .buttonStyle(PlanPillStyle(text: PlanStyle.ink, fill: PlanStyle.page))
                    .keyboardShortcut(.cancelAction)
            }
        }
    }

    private func canDelete(_ session: PlanSession) -> Bool { session.state != .done }

    // MARK: Up next

    private func upNext(_ next: NextUp) -> some View {
        HStack(spacing: 14) {
            Text("Up next").font(.system(size: 11, weight: .semibold)).foregroundColor(PlanStyle.secondary)
            Text(next.title).font(.system(size: 14, weight: .semibold)).lineLimit(1)
            Text(next.detail).font(PlanStyle.digits(12)).foregroundColor(PlanStyle.secondary)
            Spacer()
            Button { actions.startNext(next) } label: { Label("Start", systemImage: "play.fill") }
                .buttonStyle(PlanPillStyle(text: .white, fill: PlanStyle.ink))
                .accessibilityIdentifier("plan-start-next")
        }
        .padding(.horizontal, 18).padding(.vertical, 12)
        .background(RoundedRectangle(cornerRadius: PlanStyle.radius, style: .continuous).fill(Color.white))
    }

    // MARK: Footer

    private var footer: some View {
        PlanPanel {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("Steps this week").font(PlanStyle.display(17))
                    Spacer()
                    Text(PlanText.duration(snapshot.doneByDay.reduce(0) { $0 + $1.minutes }) + " done")
                        .font(PlanStyle.digits(12, weight: .medium)).foregroundColor(PlanStyle.secondary)
                }
                let most = max(snapshot.doneByDay.map(\.minutes).max() ?? 0, 60)
                HStack(alignment: .bottom, spacing: 10) {
                    ForEach(snapshot.doneByDay, id: \.day) { item in
                        VStack(spacing: 4) {
                            Text(item.minutes > 0 ? PlanText.duration(item.minutes) : " ")
                                .font(PlanStyle.digits(10)).foregroundColor(PlanStyle.secondary)
                            RoundedRectangle(cornerRadius: 4)
                                .fill(calendar.isDate(item.day, inSameDayAs: snapshot.now) ? PlanStyle.ink : PlanStyle.ink.opacity(0.35))
                                .frame(height: max(3, 54 * CGFloat(item.minutes) / CGFloat(most)))
                            Text(item.day.formatted(.dateTime.weekday(.abbreviated)))
                                .font(.system(size: 10)).foregroundColor(PlanStyle.secondary)
                        }
                        .frame(maxWidth: .infinity)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel("\(item.day.formatted(.dateTime.weekday(.wide))): \(PlanText.duration(item.minutes)) done")
                    }
                }
                .frame(height: 86, alignment: .bottom)
            }
        }
    }

    // MARK: Toast

    @ViewBuilder private var toastView: some View {
        if let toast = model.toast {
            HStack(spacing: 14) {
                Text(toast.message).font(.system(size: 13))
                if toast.undo != nil {
                    Button("Undo") { actions.undoToast(toast) }
                        .buttonStyle(.borderless).foregroundColor(Color(hex: "#9FD8D2"))
                        .keyboardShortcut("z", modifiers: .command)
                }
                Button { model.toast = nil } label: { Image(systemName: "xmark") }
                    .buttonStyle(.borderless).foregroundColor(.white.opacity(0.7)).accessibilityLabel("Dismiss")
            }
            .foregroundColor(.white)
            .padding(.horizontal, 16).padding(.vertical, 10)
            .background(Capsule().fill(PlanStyle.ink))
            .padding(.bottom, 22)
            .transition(.move(edge: .bottom).combined(with: .opacity))
            .task(id: toast.id) {
                try? await Task.sleep(nanoseconds: 8_000_000_000)
                if model.toast?.id == toast.id { model.toast = nil }
            }
        }
    }
}

// MARK: Rail row

private struct PlanRailRowView: View {
    let row: PlanRailRow
    let actions: PlanActions
    @State private var editingEffort = false
    @State private var effort = 60

    var body: some View {
        HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 3) {
                Text(row.title).font(.system(size: 14, weight: .semibold)).lineLimit(1)
                Button {
                    effort = max(row.pace.effortMinutes, 15); editingEffort = true
                } label: {
                    Text(row.detailText).font(PlanStyle.digits(12)).foregroundColor(PlanStyle.secondary)
                }
                .buttonStyle(.plain)
                .help("Effort: \(PlanText.duration(row.pace.effortMinutes)). Click to change.")
                .popover(isPresented: $editingEffort) { effortEditor }
                if let note = row.remindersNote {
                    Text(note).font(.system(size: 10)).foregroundColor(PlanStyle.secondary.opacity(0.8))
                        .help("The date here is kept in TaskReminder only. Reminders is unchanged.")
                }
            }
            .frame(width: 230, alignment: .leading)
            track.frame(height: 22)
            status.frame(width: 210, alignment: .trailing)
            Menu {
                Button("Edit…") { actions.edit(row.commitment) }
                Divider()
                Button("Remove from list") { actions.remove(row.commitment, false) }
                Button("Remove and delete planned sessions") { actions.remove(row.commitment, true) }
            } label: {
                Image(systemName: "ellipsis.circle").foregroundColor(PlanStyle.secondary)
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .help("Edit or remove. Reminders is never changed.")
            .accessibilityLabel("More for \(row.title)")
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(row.title), \(row.detailText)")
    }

    private var track: some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            let color = Color(hex: row.colorHex)
            ZStack(alignment: .leading) {
                Capsule().fill(PlanStyle.hairline).frame(height: 2)
                Capsule().fill(color.opacity(0.45)).frame(width: width * row.flagFraction, height: 2)
                Capsule().fill(color).frame(width: max(width * row.fillFraction, row.fillFraction > 0 ? 6 : 0), height: 7)
                Rectangle().fill(PlanStyle.ink).frame(width: 2, height: 16)
                    .offset(x: width * row.todayFraction - 1)
                Text("⚑").font(.system(size: 13)).foregroundColor(color)
                    .offset(x: width * row.flagFraction - 3, y: -7)
            }
            .frame(height: geometry.size.height)
        }
        .accessibilityHidden(true)
    }

    @ViewBuilder private var status: some View {
        switch row.status {
        case .onPace:
            Text("On pace").font(.system(size: 12, weight: .semibold))
                .foregroundColor(Color(hex: PlanPalette.onPace.text))
                .padding(.horizontal, 12).padding(.vertical, 6)
                .background(Capsule().fill(Color(hex: PlanPalette.onPace.fill)))
        case .shortBy(let minutes):
            Button { actions.respread(row) } label: {
                Text("Short by \(PlanText.duration(minutes)) · Re-spread").font(PlanStyle.digits(12, weight: .semibold))
            }
            .buttonStyle(PlanPillStyle(text: Color(hex: PlanPalette.short.text), fill: Color(hex: PlanPalette.short.fill)))
            .help("Move missed time and add catch-up sessions before the date")
        case .pastDue(let minutes):
            Text("Past due · \(PlanText.duration(minutes)) left").font(PlanStyle.digits(12, weight: .semibold))
                .foregroundColor(Color(hex: PlanPalette.short.text))
                .padding(.horizontal, 12).padding(.vertical, 6)
                .background(Capsule().strokeBorder(Color(hex: PlanPalette.short.text).opacity(0.5)))
        }
    }

    private var effortEditor: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Effort for \(row.title)").font(.system(size: 13, weight: .semibold))
            Stepper(value: $effort, in: 15...6000, step: 15) {
                Text(PlanText.duration(effort)).font(PlanStyle.digits(13))
            }
            HStack {
                Spacer()
                Button("Cancel") { editingEffort = false }
                Button("Save") { actions.setEffort(row, effort); editingEffort = false }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(14).frame(width: 240)
    }
}

// MARK: Day column

private struct PlanDayColumnView: View {
    let column: PlanDayColumn
    let commitments: [Commitment]
    @Binding var selection: String?
    let actions: PlanActions
    let calendar: Calendar
    @State private var isTargeted = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            header
            ForEach(column.flags) { flag in
                Text("⚑ \(flag.title)").font(.system(size: 11, weight: .semibold))
                    .foregroundColor(Color(hex: flag.colorHex)).lineLimit(1)
            }
            ForEach(Array(column.busy.enumerated()), id: \.offset) { _, item in
                Text("Busy · \(item.title), \(item.interval.start.formatted(date: .omitted, time: .shortened))")
                    .font(.system(size: 10)).foregroundColor(PlanStyle.secondary).lineLimit(1)
            }
            ForEach(column.cards) { card in
                PlanCardView(card: card, isSelected: selection == card.id)
                    .onTapGesture { selection = selection == card.id ? nil : card.id }
                    .draggable(card.id)
            }
            Spacer(minLength: 4)
            addButton
        }
        .padding(8)
        .frame(maxWidth: .infinity, minHeight: 240, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous)
            .fill(isTargeted ? PlanStyle.page : Color.clear))
        .dropDestination(for: String.self) { ids, _ in
            guard let id = ids.first else { return false }
            actions.move(id, column.date)
            return true
        } isTargeted: { isTargeted = $0 }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(column.date.formatted(.dateTime.weekday(.abbreviated)).uppercased())
                .font(.system(size: 10, weight: .semibold))
            Text(column.date.formatted(.dateTime.day())).font(PlanStyle.display(24))
            GeometryReader { geometry in
                ZStack(alignment: .leading) {
                    Capsule().fill((column.isToday ? Color.white : PlanStyle.ink).opacity(0.15))
                    Capsule().fill(column.isOverCapacity ? Color(hex: "#E8862C") : (column.isToday ? Color.white : PlanStyle.ink.opacity(0.55)))
                        .frame(width: geometry.size.width * column.loadFraction)
                }
            }
            .frame(height: 3)
            Text("\(PlanText.duration(column.loadMinutes)) of \(PlanText.duration(column.capacityMinutes))")
                .font(PlanStyle.digits(10))
                .foregroundColor(column.isOverCapacity ? Color(hex: column.isToday ? "#FFD2A8" : "#C0612B")
                                 : (column.isToday ? Color.white : PlanStyle.ink).opacity(0.7))
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .foregroundColor(column.isToday ? .white : PlanStyle.ink)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous)
            .fill(column.isToday ? PlanStyle.ink : PlanStyle.page))
        .accessibilityElement(children: .combine)
    }

    private var addButton: some View {
        Menu {
            let open = commitments.filter { $0.taskID != nil }
            if open.isEmpty { Text("No open must-be-done-by tasks") }
            ForEach(open) { commitment in
                Button(commitment.title) { actions.add(column.date, commitment) }
            }
        } label: {
            Label("Add", systemImage: "plus").font(.system(size: 11, weight: .medium))
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        .foregroundColor(PlanStyle.secondary)
        .help("Add a session in this day's first free time")
    }
}

private struct PlanCardView: View {
    let card: PlanCard
    let isSelected: Bool

    var body: some View {
        let color = Color(hex: card.colorHex)
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 4) {
                if card.style == .done { Image(systemName: "checkmark").font(.system(size: 9, weight: .bold)) }
                Text(card.title).font(.system(size: 11, weight: .semibold)).lineLimit(2)
            }
            Text(card.timeText).font(PlanStyle.digits(10)).opacity(0.8)
        }
        .padding(.horizontal, 8).padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .foregroundColor(card.style == .done ? .white : card.style == .missed ? Color(hex: PlanPalette.short.text) : color)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(card.style == .done ? color : card.style == .missed ? Color(hex: PlanPalette.short.fill).opacity(0.5) : color.opacity(0.13)))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(card.style == .missed ? Color(hex: "#E8862C") : Color.clear,
                              style: StrokeStyle(lineWidth: 1.2, dash: [4, 3])))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(isSelected ? PlanStyle.ink : Color.clear, lineWidth: 2))
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityHint("Click to select. Drag to another day to move.")
    }
}

struct PlanPillStyle: ButtonStyle {
    var text: Color
    var fill: Color

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: .semibold))
            .foregroundColor(text)
            .padding(.horizontal, 12).padding(.vertical, 6)
            .background(Capsule().fill(fill))
            .opacity(configuration.isPressed ? 0.75 : 1)
            .contentShape(Capsule())
    }
}
