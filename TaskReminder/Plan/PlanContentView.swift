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
    /// Mark a suggested task: opens the Mark sheet.
    var markSuggestion: (TaskItem) -> Void = { _ in }
    /// "Not now" on a suggestion.
    var dismissSuggestion: (PlanSuggestion) -> Void = { _ in }
    var startNext: (NextUp) -> Void = { _ in }
    /// A runway cell was clicked: add, clear or re-spread, by the cell's kind.
    var runwayTap: (RunwayRow, RunwayCell) -> Void = { _, _ in }
    var delete: (PlanSession) -> Void = { _ in }
    var undoToast: (PlanToast) -> Void = { _ in }
    /// A session dragged or resized on the hour grid, to its new time.
    var moveTo: (PlanSession, DateInterval) -> Void = { _, _ in }
    /// A session added on the hour grid: task ID, start, minutes.
    var addAt: (String, Date, Int) -> Void = { _, _, _ in }
}

struct PlanContentView: View {
    let snapshot: PlanSnapshot
    @ObservedObject var model: PlanWindowModel
    var actions: PlanActions

    private var calendar: Calendar { model.calendar }

    var body: some View {
        VStack(spacing: PlanLayout.sectionSpacing) {
            header
            // One scroll for the whole page; the week shows in full below the runway.
            ScrollViewReader { proxy in
                ScrollView(.vertical) {
                    VStack(spacing: PlanLayout.sectionSpacing) {
                        rail
                        runway
                        modeSwitch
                        if isThisWeek, let next = snapshot.nextUp { upNext(next) }
                        if model.mode == .spread { spread } else if let hours = snapshot.hours { hoursGrid(hours) }
                        if let session = snapshot.session(id: model.selectedSessionID) { drawer(session) }
                        if model.mode == .spread { footer }
                    }
                    .padding(.bottom, 4)
                }
                .onAppear { reveal(model.focusedCommitmentID, proxy) }
                .onChange(of: model.focusedCommitmentID) { reveal($0, proxy) }
            }
        }
        .padding(.horizontal, 22).padding(.top, 26).padding(.bottom, 12)
        .background(PlanStyle.page)
        .foregroundColor(PlanStyle.ink)
        .overlay(alignment: .bottom) { toastView }
        .environment(\.colorScheme, .light)
    }

    private func hoursGrid(_ hours: PlanHoursPresentation) -> some View {
        PlanHoursView(hours: hours, choices: snapshot.addChoices, now: snapshot.now, calendar: calendar,
                      selection: $model.selectedSessionID, actions: actions,
                      onPreviousWeek: { model.moveWeek(-1) }, onNextWeek: { model.moveWeek(1) })
    }

    // MARK: Header

    private var header: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(weekTitle).font(PlanStyle.display(24))
            Button { model.moveWeek(-1) } label: { Image(systemName: "chevron.left") }
                .keyboardShortcut(.leftArrow, modifiers: .command).help("Previous week (⌘←)")
            Button { model.moveWeek(1) } label: { Image(systemName: "chevron.right") }
                .keyboardShortcut(.rightArrow, modifiers: .command).help("Next week (⌘→)")
            Text(snapshot.now.formatted(.dateTime.weekday(.wide).month(.wide).day()))
                .font(.system(size: 12, weight: .medium)).foregroundColor(PlanStyle.secondary)
            if !isThisWeek {
                Button("This week") { model.goToThisWeek() }.keyboardShortcut("t", modifiers: .command)
            }
            Spacer()
            if let error = model.error {
                Text(error).font(.system(size: 12)).foregroundColor(Color(hex: PlanPalette.short.text))
                    .lineLimit(2).frame(maxWidth: 320, alignment: .trailing)
            }
        }
        .buttonStyle(.borderless)
    }

    /// The detailed views of everything this week sit below the runway.
    private var modeSwitch: some View {
        HStack {
            Text("Everything this week").font(PlanStyle.display(16))
            Spacer()
            PlanSegmented(options: PlanDisplayMode.allCases.map { ($0, $0.rawValue) }, selection: $model.mode)
                .frame(width: 170)
                .accessibilityIdentifier("plan-mode")
        }
        .padding(.horizontal, 4)
        .frame(height: PlanLayout.modeSwitchHeight)
    }

    @ViewBuilder private var runway: some View {
        if let runway = snapshot.runway {
            PlanRunwayView(runway: runway, now: snapshot.now, calendar: calendar, onTap: actions.runwayTap)
        }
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
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("Must be done by").font(PlanStyle.display(16))
                    Spacer()
                    PlanSegmented(options: [(false, "Full"), (true, "Compact")], selection: $model.compactList)
                        .frame(width: 190)
                        .help("Compact shows each item as a small chip. Full shows the timelines and suggestions.")
                        .accessibilityIdentifier("plan-list-density")
                    Button(action: actions.newCommitment) { Label("New must-be-done-by", systemImage: "plus") }
                        .buttonStyle(PlanPillStyle(text: PlanStyle.ink, fill: PlanStyle.page))
                        .accessibilityIdentifier("plan-new-commitment")
                }
                if snapshot.nextRows.isEmpty && snapshot.laterRows.isEmpty {
                    Text("Nothing has a date yet. Tasks with a due date in Reminders show here.")
                        .font(.system(size: 13)).foregroundColor(PlanStyle.secondary)
                }
                if model.compactList {
                    PlanFlowLayout(spacing: 6) {
                        ForEach(snapshot.nextRows + snapshot.laterRows) { row in
                            PlanCompactChipView(chip: .make(row, calendar: calendar), actions: actions)
                        }
                    }
                    .padding(.top, 2)
                } else {
                ForEach(snapshot.nextRows) { railRow($0) }
                if !snapshot.laterRows.isEmpty {
                    DisclosureGroup(isExpanded: $model.showsLater) {
                        VStack(spacing: 10) { ForEach(snapshot.laterRows) { railRow($0) } }
                            .padding(.top, 8)
                    } label: {
                        Text("Later (\(snapshot.laterRows.count))").font(.system(size: 13, weight: .semibold))
                    }
                }
                if !snapshot.suggestions.isEmpty { suggestedRows }
                }
            }
        }
    }

    private var suggestedRows: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text("SUGGESTED").font(PlanStyle.label).tracking(0.8).foregroundColor(PlanSuggestionStyle.ink)
                Text(PlanSuggestionStyle.caption(snapshot.suggestionSettings))
                    .font(.system(size: 11)).foregroundColor(PlanStyle.secondary)
            }
            .padding(.top, 4)
            ForEach(snapshot.suggestions) { suggestion in
                PlanSuggestionRowView(suggestion: suggestion, now: snapshot.now, calendar: calendar, actions: actions)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Suggested")
    }

    private func railRow(_ row: PlanRailRow) -> some View {
        let focused = model.focusedCommitmentID == row.id
        return PlanRailRowView(row: row, actions: actions)
            .padding(.horizontal, 8).padding(.vertical, 2)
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
        .padding(.horizontal, 16).padding(.vertical, 6)
        .frame(minHeight: 44)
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
            VStack(alignment: .leading, spacing: 1) {
                Text(row.title).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                HStack(spacing: 0) {
                    Button {
                        effort = max(row.pace.effortMinutes, 15); editingEffort = true
                    } label: {
                        Text(row.detailText).font(PlanStyle.digits(11)).foregroundColor(PlanStyle.secondary)
                    }
                    .buttonStyle(.plain)
                    .help("Effort: \(PlanText.duration(row.pace.effortMinutes)). Click to change.")
                    .popover(isPresented: $editingEffort) { effortEditor }
                    if let note = row.remindersNote {
                        Text(" · \(note)").font(.system(size: 11)).foregroundColor(PlanStyle.secondary.opacity(0.8))
                            .help("The date here is kept in TaskReminder only. Reminders is unchanged.")
                    }
                }
                .lineLimit(1)
            }
            .frame(width: PlanLayout.nameWidth, alignment: .leading)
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
        .frame(minHeight: PlanLayout.railRowHeight)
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
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Effort").font(PlanStyle.display(17))
                Text(row.title).font(.system(size: 12)).foregroundColor(PlanStyle.secondary).lineLimit(1)
            }
            PlanEffortChooser(minutes: $effort)
            HStack(spacing: 8) {
                Spacer()
                Button("Cancel") { editingEffort = false }.buttonStyle(PlanSecondaryButtonStyle())
                Button("Save") { actions.setEffort(row, effort); editingEffort = false }
                    .buttonStyle(PlanPrimaryButtonStyle()).keyboardShortcut(.defaultAction)
            }
        }
        .padding(16).frame(width: 400)
        .background(PlanStyle.page)
        .foregroundColor(PlanStyle.ink)
        .environment(\.colorScheme, .light)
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
        VStack(alignment: .leading, spacing: 5) {
            header
            ForEach(column.flags) { flag in
                Text("⚑ \(flag.title)").font(.system(size: 10, weight: .semibold))
                    .foregroundColor(Color(hex: flag.colorHex)).lineLimit(1).truncationMode(.tail)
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
        .padding(6)
        .frame(maxWidth: .infinity, minHeight: 140, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous)
            .fill(isTargeted ? PlanStyle.page : Color.clear))
        .dropDestination(for: String.self) { ids, _ in
            guard let id = ids.first else { return false }
            actions.move(id, column.date)
            return true
        } isTargeted: { isTargeted = $0 }
    }

    /// One line: "Mon 7   3h", with the load bar under it.
    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Text(column.date.formatted(.dateTime.weekday(.abbreviated))).font(.system(size: 11, weight: .semibold))
                Text(column.date.formatted(.dateTime.day())).font(PlanStyle.display(17))
                Spacer(minLength: 2)
                Text(column.loadMinutes > 0 ? PlanText.duration(column.loadMinutes) : "–")
                    .font(PlanStyle.digits(10, weight: .medium))
                    .foregroundColor(column.isOverCapacity ? Color(hex: column.isToday ? "#FFD2A8" : "#C0612B")
                                     : (column.isToday ? Color.white : PlanStyle.ink).opacity(0.7))
                    .help("\(PlanText.duration(column.loadMinutes)) of your usual \(PlanText.duration(column.capacityMinutes))")
            }
            GeometryReader { geometry in
                ZStack(alignment: .leading) {
                    Capsule().fill((column.isToday ? Color.white : PlanStyle.ink).opacity(0.15))
                    Capsule().fill(column.isOverCapacity ? Color(hex: "#E8862C") : (column.isToday ? Color.white : PlanStyle.ink.opacity(0.55)))
                        .frame(width: geometry.size.width * column.loadFraction)
                }
            }
            .frame(height: 3)
        }
        .padding(.horizontal, 9).padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .foregroundColor(column.isToday ? .white : PlanStyle.ink)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous)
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
                Text(card.title).font(.system(size: 11, weight: .semibold)).lineLimit(1).truncationMode(.tail)
            }
            Text(card.timeText).font(PlanStyle.digits(10)).opacity(0.8).lineLimit(1)
        }
        .help(card.title)
        .padding(.horizontal, 7).padding(.vertical, 4)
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

// MARK: Runway

struct PlanRunwayView: View {
    let runway: RunwayPresentation
    let now: Date
    let calendar: Calendar
    let onTap: (RunwayRow, RunwayCell) -> Void

    private let titleWidth: CGFloat = 190
    private let rowHeight: CGFloat = PlanLayout.runwayCellHeight

    private var rows: some View {
        VStack(spacing: 4) { ForEach(runway.rows) { row($0) } }
    }

    var body: some View {
        PlanPanel {
            VStack(alignment: .leading, spacing: 5) {
                Text("The runway: two weeks, every deadline").font(PlanStyle.display(16))
                header
                if runway.rows.isEmpty {
                    Text("Nothing has a date yet. Tasks with a due date in Reminders show here.")
                        .font(.system(size: 13)).foregroundColor(PlanStyle.secondary)
                }
                if runway.rows.count > RunwayPresentation.visibleRows {
                    ScrollView(.vertical) { rows }
                        .frame(height: CGFloat(RunwayPresentation.visibleRows) * (rowHeight + 4))
                } else {
                    rows
                }
                Divider()
                loadRow
                legend
            }
        }
    }

    private var header: some View {
        HStack(spacing: 4) {
            Color.clear.frame(width: titleWidth, height: 1)
            ForEach(runway.days, id: \.self) { day in
                let isToday = calendar.isDate(day, inSameDayAs: now)
                HStack(spacing: 3) {
                    Text(day.formatted(Date.FormatStyle(timeZone: calendar.timeZone).weekday(.narrow)))
                        .font(.system(size: 9, weight: .semibold)).opacity(0.7)
                    Text(day.formatted(Date.FormatStyle(timeZone: calendar.timeZone).day()))
                        .font(PlanStyle.digits(11, weight: .semibold))
                }
                .foregroundColor(isToday ? .white : PlanStyle.ink)
                .frame(maxWidth: .infinity).padding(.vertical, 3)
                .background(RoundedRectangle(cornerRadius: 6).fill(isToday ? PlanStyle.ink : Color.clear))
            }
        }
    }

    private func row(_ row: RunwayRow) -> some View {
        HStack(spacing: 4) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    Circle().fill(Color(hex: row.colorHex)).frame(width: 7, height: 7)
                    Text(row.commitment.title).font(.system(size: 12, weight: .semibold)).lineLimit(1)
                }
                Text(row.statusText).font(PlanStyle.digits(10, weight: row.isBehind ? .bold : .medium))
                    .foregroundColor(Color(hex: row.isBehind ? PlanPalette.short.text : PlanPalette.onPace.text))
            }
            .padding(.leading, 6)
            .frame(width: titleWidth, alignment: .leading)
            // Behind pace stands out: an orange edge on the left.
            .overlay(alignment: .leading) {
                Capsule().fill(Color(hex: "#E8862C")).frame(width: 3).opacity(row.isBehind ? 1 : 0)
            }
            ForEach(row.cells) { cell in
                PlanRunwayCellView(cell: cell, colorHex: row.colorHex) { onTap(row, cell) }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(row.commitment.title), \(row.statusText)")
    }

    private var loadRow: some View {
        HStack(spacing: 4) {
            Text("Load per day").font(.system(size: 11, weight: .semibold)).foregroundColor(PlanStyle.secondary)
                .frame(width: titleWidth, alignment: .leading)
            ForEach(runway.load) { item in
                Text(item.minutes > 0 ? PlanText.duration(item.minutes) : "–")
                    .font(PlanStyle.digits(10, weight: .medium))
                    .foregroundColor(item.isOver ? Color(hex: "#C0612B") : PlanStyle.secondary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 2)
                    .background(RoundedRectangle(cornerRadius: 5)
                        .fill(item.isOver ? Color(hex: PlanPalette.short.fill) : Color.clear))
                    .accessibilityLabel("\(item.day.formatted(.dateTime.weekday(.wide).day())): \(PlanText.duration(item.minutes))")
            }
        }
    }

    private var legend: some View {
        Text("Only must-be-done-by work · Solid = done · Tinted = planned · Orange dashes = missed (re-spread it) · "
             + "⚑ = must be done by · Load goes orange above your usual \(PlanText.duration(runway.capacityMinutes))")
            .font(.system(size: 10)).foregroundColor(PlanStyle.secondary)
            .lineLimit(1).truncationMode(.tail)
    }
}

private struct PlanRunwayCellView: View {
    let cell: RunwayCell
    let colorHex: String
    let onTap: () -> Void

    private var color: Color { Color(hex: colorHex) }
    private var help: String {
        switch cell.kind {
        case .planned: return "Click to clear this day's planned time (Undo available)"
        case .open: return "Click to add 30 minutes in this day's first free time"
        case .missed: return "Missed. Click to re-spread it before the date"
        case .done: return "Done"
        case .closed: return cell.isAfterFlag ? "After the must-be-done-by date" : ""
        }
    }

    var body: some View {
        Button(action: onTap) {
            ZStack {
                background
                Text(cell.text)
                    .font(PlanStyle.digits(cell.kind == .open ? 12 : 10, weight: .semibold))
                    .foregroundColor(foreground)
                    .lineLimit(1).minimumScaleFactor(0.7)
                if cell.isFlag {
                    Text("⚑").font(.system(size: 9)).foregroundColor(PlanStyle.ink)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing).padding(2)
                }
            }
            .frame(maxWidth: .infinity).frame(height: PlanLayout.runwayCellHeight)
            .overlay(alignment: .bottom) {
                if cell.isFlag { Rectangle().fill(PlanStyle.ink).frame(height: 2.5) }
            }
            .opacity(cell.isAfterFlag ? 0.35 : 1)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        // Done and closed days don't react, without the dimmed look of a disabled button.
        .allowsHitTesting(cell.kind != .done && cell.kind != .closed)
        .help(help)
        .accessibilityLabel("\(cell.day.formatted(.dateTime.weekday(.wide).month().day())): \(cell.text.isEmpty ? "nothing" : cell.text)")
        .accessibilityHint(help)
    }

    @ViewBuilder private var background: some View {
        switch cell.kind {
        case .done:
            RoundedRectangle(cornerRadius: 6).fill(color)
        case .planned:
            RoundedRectangle(cornerRadius: 6).fill(color.opacity(0.16))
        case .missed:
            RoundedRectangle(cornerRadius: 6).fill(Color(hex: PlanPalette.short.fill).opacity(0.5))
                .overlay(RoundedRectangle(cornerRadius: 6)
                    .strokeBorder(Color(hex: "#E8862C"), style: StrokeStyle(lineWidth: 1.2, dash: [4, 3])))
        case .open:
            RoundedRectangle(cornerRadius: 6).strokeBorder(PlanStyle.hairline)
        case .closed:
            RoundedRectangle(cornerRadius: 6).fill(PlanStyle.page.opacity(0.6))
        }
    }

    private var foreground: Color {
        switch cell.kind {
        case .done: return .white
        case .planned: return color
        case .missed: return Color(hex: PlanPalette.short.text)
        case .open, .closed: return PlanStyle.secondary
        }
    }
}


// MARK: Suggestions

enum PlanSuggestionStyle {
    static let ink = Color(hex: "#6D28D9")
    static let soft = Color(hex: "#7C6AB8")
    static let line = Color(hex: "#7C3AED")
    static let fill = Color(hex: "#FBF9FF")
    static let border = Color(hex: "#B9A6EA")

    static func caption(_ settings: SuggestionSettings) -> String {
        "Unmarked tasks due within \(settings.days) day\(settings.days == 1 ? "" : "s")"
            + (settings.includesNew ? " or new in Reminders" : "") + ", \(settings.maximum) at most."
    }
}

/// A suggested task in the same row style as the marked ones, faint and dashed.
private struct PlanSuggestionRowView: View {
    let suggestion: PlanSuggestion
    let now: Date
    let calendar: Calendar
    let actions: PlanActions

    var body: some View {
        HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 1) {
                Text(suggestion.task.title.isEmpty ? "Untitled task" : suggestion.task.title)
                    .font(.system(size: 13, weight: .semibold)).foregroundColor(Color(hex: "#5B3FB0")).lineLimit(1)
                Text(suggestion.detailText + (suggestion.due.map {
                    " · Reminders says \($0.formatted(Date.FormatStyle(timeZone: calendar.timeZone).month(.abbreviated).day()))"
                } ?? ""))
                .font(PlanStyle.digits(11)).foregroundColor(PlanSuggestionStyle.soft).lineLimit(1)
            }
            .frame(width: PlanLayout.nameWidth, alignment: .leading)
            track.frame(height: 22)
            Button { actions.markSuggestion(suggestion.task) } label: {
                Text("⚑ Mark").font(.system(size: 12, weight: .semibold)).foregroundColor(PlanSuggestionStyle.ink)
                    .padding(.horizontal, 14).padding(.vertical, 4)
                    .background(Capsule().fill(PlanSuggestionStyle.fill))
                    .overlay(Capsule().strokeBorder(PlanSuggestionStyle.border, style: StrokeStyle(lineWidth: 1, dash: [4, 3])))
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .frame(width: 210, alignment: .trailing)
            .help("Put it on the must-be-done-by list. Reminders stays as it is.")
            .accessibilityLabel("Mark \(suggestion.task.title) must be done by")
            Button("Not now") { actions.dismissSuggestion(suggestion) }
                .buttonStyle(.plain).font(.system(size: 11)).foregroundColor(PlanStyle.secondary).underline()
                .help("Hide it until its date gets closer")
        }
        .padding(.vertical, 2)
        .frame(minHeight: PlanLayout.railRowHeight)
        .overlay(alignment: .top) {
            Rectangle().fill(Color.clear).frame(height: 1)
                .overlay(Rectangle().stroke(Color(hex: "#E2D8FA"), style: StrokeStyle(lineWidth: 1, dash: [3, 3])))
                .offset(y: -3)
        }
        .accessibilityElement(children: .contain)
    }

    private var track: some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            let fractions = PlanRail.trackFractions(due: suggestion.due, now: now, calendar: calendar)
            ZStack(alignment: .leading) {
                Capsule().fill(PlanStyle.hairline).frame(height: 2)
                if let flag = fractions.flag {
                    Path { path in
                        path.move(to: CGPoint(x: 0, y: 11)); path.addLine(to: CGPoint(x: width * flag, y: 11))
                    }
                    .stroke(PlanSuggestionStyle.line.opacity(0.55), style: StrokeStyle(lineWidth: 2, dash: [4, 3]))
                    Text("⚑").font(.system(size: 13)).foregroundColor(PlanSuggestionStyle.line)
                        .offset(x: width * flag - 3, y: -7)
                } else {
                    Text("no date yet").font(.system(size: 10)).foregroundColor(Color(hex: "#8B7BC4"))
                        .offset(x: width * fractions.today + 8, y: -7)
                }
                Rectangle().fill(PlanStyle.ink).frame(width: 2, height: 16).offset(x: width * fractions.today - 1)
            }
            .frame(height: geometry.size.height)
        }
        .accessibilityHidden(true)
    }
}


// MARK: Compact list

/// Chips that wrap onto as many lines as they need.
struct PlanFlowLayout: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, line: CGFloat = 0, widest: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width { x = 0; y += line + spacing; line = 0 }
            x += size.width + spacing
            line = max(line, size.height)
            widest = max(widest, x - spacing)
        }
        return CGSize(width: width.isFinite ? width : widest, height: y + line)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, line: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x > bounds.minX, x + size.width > bounds.maxX { x = bounds.minX; y += line + spacing; line = 0 }
            view.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            line = max(line, size.height)
        }
    }
}

/// One must-be-done-by item as a pill: dot, name, days left, a tiny progress bar and its status.
private struct PlanCompactChipView: View {
    let chip: CompactCommitmentChip
    let actions: PlanActions

    var body: some View {
        let color = Color(hex: chip.row.colorHex)
        HStack(spacing: 7) {
            Circle().fill(color).frame(width: 8, height: 8)
            Menu {
                Button("Edit…") { actions.edit(chip.row.commitment) }
                Divider()
                Button("Remove from list") { actions.remove(chip.row.commitment, false) }
                Button("Remove and delete planned sessions") { actions.remove(chip.row.commitment, true) }
            } label: {
                Text(chip.row.title).font(.system(size: 12, weight: .semibold)).foregroundColor(PlanStyle.ink)
                    .lineLimit(1).truncationMode(.tail)
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden)
            .frame(maxWidth: 230, alignment: .leading).fixedSize(horizontal: true, vertical: false)
            Text(chip.daysText).font(.system(size: 11, weight: .semibold, design: .monospaced))
                .foregroundColor(chip.isLate ? PlanStyle.warning : PlanStyle.secondary)
            ZStack(alignment: .leading) {
                Capsule().fill(PlanStyle.hairline)
                Capsule().fill(color).frame(width: 38 * chip.progress)
            }
            .frame(width: 38, height: 4)
            .accessibilityHidden(true)
            status
        }
        .padding(.leading, 10).padding(.trailing, 4).padding(.vertical, 4)
        .background(PlanOutlinedCapsule(border: PlanStyle.ink.opacity(0.14)))
        .help(chip.help)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(chip.help)
    }

    @ViewBuilder private var status: some View {
        switch chip.status {
        case .pastDue:
            Text(chip.statusText).font(.system(size: 11, weight: .semibold)).foregroundColor(PlanStyle.warning)
                .padding(.horizontal, 8).padding(.vertical, 3)
                .background(Capsule().strokeBorder(PlanStyle.warning.opacity(0.6)))
        case .short:
            Button { actions.respread(chip.row) } label: {
                Text(chip.statusText).font(PlanStyle.digits(11, weight: .semibold)).foregroundColor(PlanStyle.warning)
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background(Capsule().fill(PlanStyle.warningFill))
            }
            .buttonStyle(.plain)
            .help("Short by \(PlanText.duration({ if case .short(let m) = chip.status { return m } else { return 0 } }())). Click to re-spread.")
        case .onPace:
            Text(chip.statusText).font(.system(size: 11, weight: .semibold)).foregroundColor(Color(hex: "#22409A"))
                .padding(.horizontal, 8).padding(.vertical, 3)
                .background(Capsule().fill(Color(hex: "#EAF0FF")))
        }
    }
}
