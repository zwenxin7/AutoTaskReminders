import SwiftUI

/// The week as hours, in the Plan look: classes and shifts, every session, and every
/// must-be-done-by flag. Drag a block to move it, drag its bottom edge to change its length,
/// click empty time to add a session and click a block to open its details.
struct PlanHoursView: View {
    let hours: PlanHoursPresentation
    let choices: [PlanTaskChoice]
    let now: Date
    let calendar: Calendar
    @Binding var selection: String?
    let actions: PlanActions
    let onPreviousWeek: () -> Void
    let onNextWeek: () -> Void

    static let hourHeight: CGFloat = 46
    private let labelWidth: CGFloat = 52
    @State private var pendingAdd: PendingAdd?

    struct PendingAdd: Identifiable, Equatable {
        var id: Date { start }
        var start: Date
    }

    private var gridHeight: CGFloat { CGFloat(hours.lastHour - hours.firstHour) * Self.hourHeight }

    var body: some View {
        PlanPanel {
            VStack(alignment: .leading, spacing: 14) {
                header
                dayHeaders
                grid
            }
        }
    }

    private var header: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 3) {
                Text(hours.title).font(PlanStyle.display(19))
                Text("Your classes and shifts, every work session, and every must-be-done-by flag in one place.")
                    .font(.system(size: 12)).foregroundColor(PlanStyle.secondary)
            }
            Spacer()
            Button(action: onPreviousWeek) { Label("Week", systemImage: "chevron.left") }
                .buttonStyle(PlanSecondaryButtonStyle()).accessibilityLabel("Previous week")
            Button(action: onNextWeek) {
                HStack(spacing: 5) { Text("Week"); Image(systemName: "chevron.right") }
            }
            .buttonStyle(PlanSecondaryButtonStyle()).accessibilityLabel("Next week")
        }
    }

    /// Every header is as tall as the one with the most flags, so the grid lines up.
    private var headerHeight: CGFloat {
        52 + CGFloat(hours.days.map(\.flags.count).max() ?? 0) * 14
    }

    private var dayHeaders: some View {
        HStack(spacing: 6) {
            Color.clear.frame(width: labelWidth, height: 1)
            ForEach(hours.days) { day in
                VStack(alignment: .leading, spacing: 1) {
                    Text(day.date.formatted(Date.FormatStyle(timeZone: calendar.timeZone).weekday(.abbreviated)).uppercased())
                        .font(.system(size: 10, weight: .semibold))
                    HStack(alignment: .firstTextBaseline) {
                        Text(day.date.formatted(Date.FormatStyle(timeZone: calendar.timeZone).day())).font(PlanStyle.display(22))
                        Spacer(minLength: 2)
                        Text(day.loadMinutes > 0 ? PlanText.duration(day.loadMinutes) : "")
                            .font(PlanStyle.digits(10, weight: .medium)).opacity(0.75)
                    }
                    ForEach(day.flags) { flag in
                        Text("⚑ \(flag.title)").font(.system(size: 10, weight: .semibold)).lineLimit(1)
                            .foregroundColor(day.isToday ? .white : Color(hex: flag.colorHex))
                    }
                }
                .padding(.horizontal, 10).padding(.vertical, 7)
                .frame(maxWidth: .infinity, minHeight: headerHeight, maxHeight: headerHeight, alignment: .topLeading)
                .foregroundColor(day.isToday ? .white : PlanStyle.ink)
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(day.isToday ? PlanStyle.ink : PlanStyle.page))
                .accessibilityElement(children: .combine)
            }
        }
    }

    private var grid: some View {
        HStack(alignment: .top, spacing: 6) {
            VStack(alignment: .trailing, spacing: 0) {
                ForEach(hours.firstHour..<hours.lastHour, id: \.self) { hour in
                    Text(Self.hourLabel(hour)).font(.system(size: 10, weight: .medium))
                        .foregroundColor(PlanStyle.secondary)
                        .frame(height: Self.hourHeight, alignment: .top)
                        .offset(y: -6)
                }
            }
            .frame(width: labelWidth, alignment: .trailing)
            GeometryReader { geometry in
                let columnWidth = (geometry.size.width - 6 * 6) / 7
                HStack(alignment: .top, spacing: 6) {
                    ForEach(hours.days) { day in
                        dayColumn(day, columnWidth: columnWidth)
                    }
                }
            }
            .frame(height: gridHeight)
        }
        .popover(item: $pendingAdd) { pending in addPopover(pending) }
    }

    private func dayColumn(_ day: PlanHoursDay, columnWidth: CGFloat) -> some View {
        ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(day.isToday ? PlanStyle.ink.opacity(0.05) : PlanStyle.page.opacity(0.55))
            VStack(spacing: 0) {
                ForEach(hours.firstHour..<hours.lastHour, id: \.self) { _ in
                    Rectangle().fill(PlanStyle.hairline).frame(height: 0.5)
                    Spacer(minLength: 0).frame(height: Self.hourHeight - 0.5)
                }
            }
            Color.clear.contentShape(Rectangle())
                .gesture(SpatialTapGesture().onEnded { value in
                    guard !choices.isEmpty else { return }
                    let start = PlanHoursPresentation.time(on: day.date, offsetMinutes: Double(value.location.y / Self.hourHeight * 60),
                                                           firstHour: hours.firstHour, calendar: calendar)
                    pendingAdd = PendingAdd(start: start)
                })
                .help("Click to add a session here")
            ForEach(day.blocks) { block in
                PlanHourBlockView(block: block, isSelected: selection == block.id,
                                  hourHeight: Self.hourHeight, columnWidth: columnWidth,
                                  firstHour: hours.firstHour, calendar: calendar,
                                  onSelect: { selection = selection == block.id ? nil : block.id },
                                  onMove: { interval in if let session = block.session { actions.moveTo(session, interval) } })
            }
        }
        .frame(width: columnWidth, height: gridHeight)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private func addPopover(_ pending: PendingAdd) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Add 30 minutes at \(pending.start.formatted(date: .omitted, time: .shortened))")
                .font(.system(size: 12, weight: .semibold))
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(choices) { choice in
                        Button {
                            actions.addAt(choice.id, pending.start, 30)
                            pendingAdd = nil
                        } label: {
                            HStack(spacing: 7) {
                                Circle().fill(choice.colorHex.map { Color(hex: $0) } ?? PlanStyle.tertiary).frame(width: 7, height: 7)
                                Text(choice.title).font(.system(size: 12)).lineLimit(1)
                                Spacer()
                            }
                            .padding(.horizontal, 8).padding(.vertical, 5)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .frame(maxHeight: 240)
        }
        .padding(12).frame(width: 260)
        .background(PlanStyle.page).foregroundColor(PlanStyle.ink)
        .environment(\.colorScheme, .light)
    }

    static func hourLabel(_ hour: Int) -> String {
        let value = hour % 12 == 0 ? 12 : hour % 12
        return "\(value) \(hour < 12 || hour == 24 ? "AM" : "PM")"
    }
}

private struct PlanHourBlockView: View {
    let block: PlanHourBlock
    let isSelected: Bool
    let hourHeight: CGFloat
    let columnWidth: CGFloat
    let firstHour: Int
    let calendar: Calendar
    let onSelect: () -> Void
    let onMove: (DateInterval) -> Void
    @State private var drag: CGSize = .zero
    @State private var stretch: CGFloat = 0

    private var color: Color { Color(hex: block.colorHex) }
    private var top: CGFloat {
        CGFloat(CalendarGridRules.minute(block.start, calendar: calendar) - Double(firstHour * 60)) / 60 * hourHeight
    }
    private var height: CGFloat {
        max(CGFloat(block.end.timeIntervalSince(block.start) / 3600) * hourHeight, 18)
    }
    private var width: CGFloat { (columnWidth - 4) / CGFloat(max(block.columnCount, 1)) }

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(block.title).font(.system(size: 10.5, weight: .semibold)).lineLimit(height > 34 ? 2 : 1)
            if height > 30 {
                Text(block.timeText).font(PlanStyle.digits(9.5)).opacity(0.85).lineLimit(1)
            }
        }
        .foregroundColor(foreground)
        .padding(.horizontal, 6).padding(.vertical, 4)
        .frame(width: width, height: height + stretch, alignment: .topLeading)
        .background(background)
        .overlay(alignment: .bottom) {
            if block.isEditable {
                Color.clear.frame(height: 7).contentShape(Rectangle())
                    .onHover { inside in (inside ? NSCursor.resizeUpDown : NSCursor.arrow).set() }
                    .gesture(DragGesture(minimumDistance: 2)
                        .onChanged { stretch = $0.translation.height }
                        .onEnded { value in
                            stretch = 0
                            onMove(PlanHoursPresentation.resized(block, minutes: Double(value.translation.height / hourHeight * 60),
                                                                 calendar: calendar))
                        })
            }
        }
        .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous)
            .strokeBorder(isSelected ? PlanStyle.ink : Color.clear, lineWidth: 2))
        .offset(x: 2 + CGFloat(block.column) * width + drag.width, y: top + drag.height)
        .zIndex(drag == .zero ? 0 : 10)
        .onTapGesture { if block.session != nil { onSelect() } }
        .gesture(block.isEditable ? DragGesture(minimumDistance: 4)
            .onChanged { drag = $0.translation }
            .onEnded { value in
                drag = .zero
                let days = Int((value.translation.width / (columnWidth + 6)).rounded())
                onMove(PlanHoursPresentation.moved(block, days: days, minutes: Double(value.translation.height / hourHeight * 60),
                                                   calendar: calendar))
            } : nil)
        .help(block.isEditable ? "Drag to move · drag the bottom edge to change length · click for details" : block.title)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(block.session != nil ? .isButton : [])
    }

    private var foreground: Color {
        switch block.style {
        case .done: return .white
        case .planned: return color
        case .missed: return PlanStyle.warning
        case .neutral, .event: return PlanStyle.ink.opacity(0.75)
        }
    }

    @ViewBuilder private var background: some View {
        let shape = RoundedRectangle(cornerRadius: 7, style: .continuous)
        switch block.style {
        case .done:
            shape.fill(color)
        case .planned:
            shape.fill(color.opacity(0.14)).overlay(shape.strokeBorder(color.opacity(0.7), lineWidth: 1))
        case .missed:
            shape.fill(PlanStyle.warningFill.opacity(0.55))
                .overlay(shape.strokeBorder(Color(hex: "#E8862C"), style: StrokeStyle(lineWidth: 1.2, dash: [4, 3])))
        case .neutral:
            shape.fill(PlanStyle.ink.opacity(0.08))
        case .event:
            shape.fill(PlanStyle.ink.opacity(0.05))
                .overlay(PlanHatching().clipShape(shape))
                .overlay(shape.strokeBorder(PlanStyle.ink.opacity(0.12), lineWidth: 1))
        }
    }
}

/// Diagonal lines for calendar events.
private struct PlanHatching: View {
    var body: some View {
        Canvas { context, size in
            var path = Path()
            var x: CGFloat = -size.height
            while x < size.width {
                path.move(to: CGPoint(x: x, y: size.height))
                path.addLine(to: CGPoint(x: x + size.height, y: 0))
                x += 7
            }
            context.stroke(path, with: .color(PlanStyle.ink.opacity(0.10)), lineWidth: 1)
        }
    }
}
