import SwiftUI

/// "Your focus day": every focus stretch over the chosen days, folded onto one day.
/// Each stretch is a translucent layer, so the hours shared by more days look more solid.
struct FocusDayFoldView: View {
    @ObservedObject private var analytics = BehaviorAnalyticsStore.shared
    @ObservedObject private var work: WorkHistoryStore
    @ObservedObject private var themes = ListThemeStore.shared
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var span: FocusDayFold.Span = .twoWeeks
    @State private var folded = true
    @State private var fold = FocusDayFold.empty
    @State private var previous = FocusDayFold.empty
    /// The minute of the day being read with the pointer or keyboard.
    @State private var reading: Int?
    @FocusState private var graphFocused: Bool

    private let axisWidth: CGFloat = 40
    private let gutterWidth: CGFloat = 84
    private let laneLabelHeight: CGFloat = 18
    private let estimateHelp = "Before timed work was recorded, the app saved only when progress was recorded and the focus time since. Those stretches are estimated to end when progress was saved, so a pause makes their start look later."

    init(work: WorkHistoryStore = .shared) {
        self.work = work
    }

    private var foldColor: Color { Color(hex: colorScheme == .dark ? "#3D9BFF" : "#0A64E0") }
    private var startColor: Color { Color(hex: colorScheme == .dark ? "#30D158" : "#1D7F37") }
    private var primeColor: Color { Color(hex: colorScheme == .dark ? "#E9C783" : "#926522") }
    private var counted: Int { fold.countedDays.count }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) { title; Spacer(minLength: 0); spanPicker }
            HStack(spacing: 8) {
                readout
                Spacer(minLength: 6)
                Picker("Layout", selection: $folded) {
                    Text("Folded").tag(true)
                    Text("Unfold").tag(false)
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .controlSize(.small)
                .fixedSize()
                .help("Folded stacks every day on one timeline. Unfold puts the days side by side.")
                .accessibilityIdentifier("focus-day-layout")
            }
            graph
                .frame(minHeight: 170, idealHeight: 280, maxHeight: .infinity)
            legend
            if counted > 0 {
                Divider()
                insights
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(WorkspaceSurface())
        .cornerRadius(14)
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Color.primary.opacity(0.09), lineWidth: 0.5))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("achievement-focus-day")
        .onAppear { reload() }
        .onChange(of: span) { _ in
            reading = nil
            reload()
        }
        .onChange(of: analytics.revision) { _ in reload() }
        // Today isn't shown, so a running timer doesn't need a redraw every minute.
        .onReceive(work.$runs.map(Self.finishedRuns).removeDuplicates()) { _ in reload() }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in reload() }
        .onReceive(NotificationCenter.default.publisher(for: .NSSystemTimeZoneDidChange)) { _ in reload() }
    }

    private var title: some View {
        Text("Your focus day")
            .font(.system(size: 14, weight: .semibold))
            .lineLimit(1)
            .minimumScaleFactor(0.8)
    }

    private var spanPicker: some View {
        Picker("Days to fold", selection: $span) {
            ForEach(FocusDayFold.Span.allCases) { span in
                Text(span.title).tag(span)
            }
        }
        .labelsHidden()
        .pickerStyle(.segmented)
        .controlSize(.small)
        .fixedSize()
        .accessibilityIdentifier("focus-day-span")
    }

    // MARK: Readout

    @ViewBuilder private var readout: some View {
        Group {
            if let minute = reading, counted > 0 {
                let text = (Text(time(minute)).fontWeight(.semibold).foregroundColor(.textPrimary)
                    + Text(" · focusing on \(fold.density[minute]) of \(days(counted))")).lineLimit(1)
                // The dots say which days, when there's room for them.
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 6) {
                        text.fixedSize()
                        HStack(spacing: 2) {
                            ForEach(fold.days) { day in
                                Circle()
                                    .fill(!day.counts ? Color.clear
                                          : day.isFocusing(atMinute: minute) ? foldColor : Color.primary.opacity(0.15))
                                    .overlay(Circle().strokeBorder(Color.primary.opacity(day.counts ? 0 : 0.2), lineWidth: 0.5))
                                    .frame(width: 5, height: 5)
                            }
                        }
                        .accessibilityHidden(true)
                    }
                    text
                }
            } else {
                ViewThatFits(in: .horizontal) {
                    Text("\(dateRange) · \(days(counted)) with focus").fixedSize()
                    Text("\(days(counted)) with focus").lineLimit(1)
                }
            }
        }
        .font(.system(size: 11))
        .foregroundColor(.textSecondary)
        .monospacedDigit()
    }

    // MARK: Graph

    private var graph: some View {
        GeometryReader { proxy in
            let plotWidth = max(1, proxy.size.width - axisWidth - gutterWidth)
            let height = max(1, proxy.size.height - laneLabelHeight)
            let range = fold.visibleMinutes
            let scale = height / CGFloat(range.upperBound - range.lowerBound)
            let y = { (minute: Double) in CGFloat(minute - Double(range.lowerBound)) * scale }

            ZStack(alignment: .topLeading) {
                grid(range: range, plotWidth: plotWidth, y: y)
                lanes(plotWidth: plotWidth, height: height)
                Text("\(days(counted)) folded together")
                    .font(.system(size: 10.5))
                    .foregroundColor(.textSecondary)
                    .frame(width: plotWidth)
                    .offset(x: axisWidth, y: height + 4)
                    .opacity(folded && counted > 0 ? 1 : 0)
                    .animation(reduceMotion ? nil : .easeInOut(duration: 0.3), value: folded)
                bands(plotWidth: plotWidth, y: y)
                if counted > 0 {
                    markers(plotWidth: plotWidth, height: height, y: y)
                } else {
                    Text("No focus in the last \(span.periodName).")
                        .font(.system(size: 12))
                        .foregroundColor(.textSecondary)
                        .frame(width: plotWidth, height: height)
                        .offset(x: axisWidth)
                }
                if let minute = reading, counted > 0 {
                    Rectangle()
                        .fill(Color.primary.opacity(0.55))
                        .frame(width: plotWidth, height: 1)
                        .offset(x: axisWidth, y: y(Double(minute)))
                    Text("\(fold.density[minute]) of \(counted)")
                        .font(.system(size: 11, weight: .semibold))
                        .monospacedDigit()
                        .foregroundColor(.white)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1)
                        .background(foldColor.opacity(fold.density[minute] > 0 ? 1 : 0.55), in: Capsule())
                        .fixedSize()
                        .offset(x: axisWidth + plotWidth + 6, y: y(Double(minute)) - 9)
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topLeading)
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                switch phase {
                case .active(let point) where point.x >= axisWidth - 8 && point.x <= axisWidth + plotWidth
                    && point.y >= 0 && point.y <= height && counted > 0:
                    let minute = Int((Double(point.y / scale) + Double(range.lowerBound)).rounded())
                    reading = min(range.upperBound - 1, max(range.lowerBound, minute))
                default:
                    if !graphFocused { reading = nil }
                }
            }
            .onTapGesture(count: 2) { folded.toggle() }
        }
        .focusable(counted > 0)
        .focused($graphFocused)
        .onMoveCommand { direction in
            switch direction {
            case .up: step(-15)
            case .down: step(15)
            default: break
            }
        }
        .onChange(of: graphFocused) { focused in
            reading = focused ? fold.primeTime?.lowerBound : nil
        }
        .accessibilityElement(children: .ignore)
        // macOS doesn't expose a value here, so the time being read leads the label.
        .accessibilityLabel((reading.map { "\(time($0)), focusing on \(fold.density[$0]) of \(days(counted)). " } ?? "")
                            + accessibilitySummary)
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: step(15)
            case .decrement: step(-15)
            @unknown default: break
            }
        }
        .accessibilityIdentifier("focus-day-graph")
    }

    private func grid(range: ClosedRange<Int>, plotWidth: CGFloat, y: @escaping (Double) -> CGFloat) -> some View {
        let labelStep = range.upperBound - range.lowerBound > 600 ? 120 : 60
        return ForEach(Array(stride(from: range.lowerBound, through: range.upperBound, by: 60)), id: \.self) { minute in
            Rectangle()
                .fill(Color.primary.opacity(0.07))
                .frame(width: plotWidth, height: 0.5)
                .offset(x: axisWidth, y: y(Double(minute)))
            if (minute - range.lowerBound) % labelStep == 0 {
                Text(hourLabel(minute))
                    .font(.system(size: 10))
                    .foregroundColor(.textSecondary)
                    .lineLimit(1)
                    .frame(width: axisWidth - 7, alignment: .trailing)
                    .offset(y: y(Double(minute)) - 7)
            }
        }
    }

    /// One lane per day when unfolded. Days without focus stay visible and empty.
    private func lanes(plotWidth: CGFloat, height: CGFloat) -> some View {
        let laneWidth = plotWidth / CGFloat(max(1, fold.days.count))
        return ForEach(Array(fold.days.enumerated()), id: \.element.id) { index, day in
            RoundedRectangle(cornerRadius: 3, style: .continuous)
                .fill(Color.primary.opacity(day.counts ? 0.045 : 0.018))
                .frame(width: max(1, laneWidth - 2), height: height)
                .offset(x: axisWidth + laneWidth * CGFloat(index) + 1)
                .opacity(folded ? 0 : 1)
            if let label = laneLabel(day) {
                Text(label)
                    .font(.system(size: 10))
                    .foregroundColor(day.counts ? .textSecondary : .textSecondary.opacity(0.6))
                    .lineLimit(1)
                    .fixedSize()
                    .frame(width: laneWidth)
                    .offset(x: axisWidth + laneWidth * CGFloat(index), y: height + 4)
                    .opacity(folded ? 0 : 1)
            }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.3), value: folded)
    }

    private func bands(plotWidth: CGFloat, y: @escaping (Double) -> CGFloat) -> some View {
        let laneWidth = plotWidth / CGFloat(max(1, fold.days.count))
        let layer = FocusDayFold.layerOpacity(peak: fold.peak)
        return ForEach(Array(fold.days.enumerated()), id: \.element.id) { index, day in
            ForEach(Array(day.stretches.enumerated()), id: \.element.id) { order, stretch in
                let color = listColor(stretch.listIdentifier)
                let top = y(stretch.startMinute)
                RoundedRectangle(cornerRadius: 3, style: .continuous)
                    .fill(folded ? foldColor : color)
                    .opacity(folded ? layer : stretch.isEstimated ? 0.5 : 0.9)
                    .overlay(
                        RoundedRectangle(cornerRadius: 3, style: .continuous)
                            .strokeBorder(color, style: StrokeStyle(lineWidth: 1, dash: [3, 2]))
                            .opacity(!folded && stretch.isEstimated ? 1 : 0)
                    )
                    // Each day's first start.
                    .overlay(alignment: .top) {
                        Rectangle().fill(startColor).frame(height: 2)
                            .opacity(!folded && order == 0 && day.counts ? 1 : 0)
                    }
                    .frame(width: folded ? plotWidth : max(1, laneWidth - 2),
                           height: max(1, y(stretch.endMinute) - top))
                    .offset(x: axisWidth + (folded ? 0 : laneWidth * CGFloat(index) + 1), y: top)
                    .help(folded ? "" : stretchHelp(stretch, on: day.date))
                    .allowsHitTesting(!folded)
                    .animation(foldAnimation(lane: index), value: folded)
            }
        }
    }

    /// Usual start, prime time and usual wrap-up, with their labels kept apart on the right.
    private func markers(plotWidth: CGFloat, height: CGFloat, y: @escaping (Double) -> CGFloat) -> some View {
        let start = fold.usualStart.map(FocusDayFold.roundedMinute)
        let end = fold.usualWrapUp.map(FocusDayFold.roundedMinute)
        var notes: [(label: String, value: Int, color: Color, y: CGFloat)] = []
        if let start { notes.append(("usual start", start, startColor, y(Double(start)))) }
        if let prime = fold.primeTime {
            notes.append(("prime time", prime.lowerBound, primeColor,
                          (y(Double(prime.lowerBound)) + y(Double(prime.upperBound))) / 2))
        }
        if let end { notes.append(("usual wrap-up", end, .textSecondary, y(Double(end)))) }
        notes.sort { $0.y < $1.y }
        for index in notes.indices.dropFirst() { notes[index].y = max(notes[index].y, notes[index - 1].y + 30) }
        let gutterX = axisWidth + plotWidth

        return ZStack(alignment: .topLeading) {
            if folded {
                ForEach(fold.countedDays) { day in
                    if let first = day.firstStart {
                        Rectangle().fill(startColor.opacity(0.8))
                            .frame(width: 5, height: 2)
                            .offset(x: axisWidth - 7, y: y(first) - 1)
                    }
                }
            }
            if let start { rule(at: y(Double(start)), width: plotWidth, color: startColor) }
            if let end { rule(at: y(Double(end)), width: plotWidth, color: .textSecondary.opacity(0.8)) }
            if let prime = fold.primeTime {
                Path { path in
                    let top = y(Double(prime.lowerBound)), bottom = y(Double(prime.upperBound))
                    path.move(to: CGPoint(x: gutterX + 4, y: top))
                    path.addLine(to: CGPoint(x: gutterX + 9, y: top))
                    path.addLine(to: CGPoint(x: gutterX + 9, y: bottom))
                    path.addLine(to: CGPoint(x: gutterX + 4, y: bottom))
                }
                .stroke(primeColor, style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
            }
            ForEach(notes.indices, id: \.self) { index in
                VStack(alignment: .leading, spacing: 0) {
                    Text(notes[index].label)
                        .font(.system(size: 10))
                        .foregroundColor(notes[index].color)
                    Text(time(notes[index].value))
                        .font(.system(size: 11.5, weight: .semibold))
                        .monospacedDigit()
                }
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .frame(width: gutterWidth - 14, alignment: .leading)
                .offset(x: gutterX + 14, y: notes[index].y - 14)
            }
        }
        .opacity(reading == nil ? 1 : 0.25)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func rule(at y: CGFloat, width: CGFloat, color: Color) -> some View {
        Path { path in
            path.move(to: CGPoint(x: axisWidth, y: y))
            path.addLine(to: CGPoint(x: axisWidth + width, y: y))
        }
        .stroke(color, style: StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
    }

    // MARK: Legend and insights

    @ViewBuilder private var legend: some View {
        if counted > 0 {
            HStack(alignment: .center, spacing: 6) {
                if folded {
                    let peak = max(1, fold.peak)
                    Text("1 day")
                    HStack(spacing: 1) {
                        ForEach(1...peak, id: \.self) { layers in
                            RoundedRectangle(cornerRadius: 2)
                                .fill(foldColor.opacity(FocusDayFold.solidity(layers: layers, peak: peak)))
                                .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 2))
                                .frame(width: max(4, min(14, 120 / CGFloat(peak))), height: 10)
                        }
                    }
                    .accessibilityHidden(true)
                    if peak > 1 { Text("\(peak) days") }
                    Spacer(minLength: 6)
                    if fold.hasEstimates {
                        Text("Includes estimates").help(estimateHelp)
                    }
                } else {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 120), spacing: 8, alignment: .leading)],
                              alignment: .leading, spacing: 4) {
                        ForEach(legendLists, id: \.id) { list in
                            HStack(spacing: 5) {
                                Circle().fill(listColor(list.id)).frame(width: 7, height: 7)
                                Text(list.name).lineLimit(1)
                            }
                        }
                        if fold.hasEstimates {
                            HStack(spacing: 5) {
                                RoundedRectangle(cornerRadius: 2)
                                    .strokeBorder(Color.textSecondary, style: StrokeStyle(lineWidth: 1, dash: [3, 2]))
                                    .frame(width: 10, height: 10)
                                Text("Estimated")
                            }
                            .help(estimateHelp)
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel("Estimated")
                        }
                    }
                }
            }
            .font(.system(size: 11))
            .foregroundColor(.textSecondary)
        }
    }

    private var insights: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let start = fold.usualStart {
                insight("Usual start", value: time(FocusDayFold.roundedMinute(start)), note: startNote, color: startColor)
            }
            if let prime = fold.primeTime {
                insight("Prime time", value: timeRange(prime),
                        note: "On \(fold.primeDays) of \(days(counted))", color: primeColor)
            }
            if let end = fold.usualWrapUp {
                insight("Usual wrap-up", value: time(FocusDayFold.roundedMinute(end)),
                        note: counted > 1 ? fold.latestFinish.map { "Latest \(time(Int($0.rounded())))" } : nil,
                        color: .textSecondary)
            }
        }
    }

    private func insight(_ label: String, value: String, note: String?, color: Color) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(label)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundColor(color)
                .frame(width: 88, alignment: .leading)
            let valueText = Text(value).font(.system(size: 14)).monospacedDigit()
            let noteText = Text(note ?? "").font(.system(size: 11)).foregroundColor(.textSecondary)
            // One line when the note fits beside the value.
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: 8) { valueText; noteText }.fixedSize()
                VStack(alignment: .leading, spacing: 1) {
                    valueText
                    noteText.fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([label, value, note].compactMap { $0 }.joined(separator: ", "))
    }

    private var startNote: String? {
        guard let start = fold.usualStart else { return nil }
        if let earlier = previous.usualStart {
            let change = FocusDayFold.roundedMinute(earlier) - FocusDayFold.roundedMinute(start)
            let before = "the \(span.periodName) before"
            if abs(change) < 5 { return "About the same as \(before)" }
            return "\(ListFocusReport.duration(TimeInterval(abs(change) * 60))) \(change > 0 ? "earlier" : "later") than \(before)"
        }
        return counted > 1 ? fold.earliestStart.map { "Earliest \(time(Int($0.rounded())))" } : nil
    }

    // MARK: Helpers

    static func finishedRuns(_ runs: [WorkRun]) -> [WorkRun] {
        let today = Calendar.current.startOfDay(for: Date())
        return runs.filter { $0.start < today }
    }

    private func reload() {
        let events = analytics.fetchAllEvents()
        let runs = work.runs
        fold = FocusDayFold.make(events: events, runs: runs, span: span)
        previous = FocusDayFold.make(events: events, runs: runs, span: span, offset: 1)
        if let minute = reading, !fold.visibleMinutes.contains(minute) || fold.countedDays.isEmpty { reading = nil }
    }

    private func step(_ minutes: Int) {
        guard counted > 0 else { return }
        let range = fold.visibleMinutes
        let current = reading ?? fold.primeTime?.lowerBound ?? range.lowerBound
        reading = min(range.upperBound - 1, max(range.lowerBound, current + minutes))
    }

    private func foldAnimation(lane: Int) -> Animation? {
        guard !reduceMotion else { return nil }
        let count = max(1, fold.days.count)
        let stagger = min(0.016, 0.32 / Double(count))
        let order = folded ? count - 1 - lane : lane
        return .timingCurve(0.65, 0, 0.25, 1, duration: 0.55).delay(Double(order) * stagger)
    }

    private var legendLists: [(id: String?, name: String)] {
        var seen: [String?] = []
        for day in fold.countedDays {
            for stretch in day.stretches where !seen.contains(stretch.listIdentifier) { seen.append(stretch.listIdentifier) }
        }
        return seen.map { id in (id, id.flatMap { themes.lists[$0]?.title } ?? "Unassigned") }
    }

    private func listColor(_ identifier: String?) -> Color {
        themes.colorHex(for: identifier).map { Color(hex: $0) } ?? .secondary
    }

    private func laneLabel(_ day: FocusDayFold.Day) -> String? {
        let calendar = Calendar.current
        switch span {
        case .week: return day.date.formatted(.dateTime.weekday(.abbreviated))
        case .twoWeeks: return day.date.formatted(.dateTime.weekday(.narrow))
        case .month: return calendar.component(.weekday, from: day.date) == 2 ? "\(calendar.component(.day, from: day.date))" : nil
        }
    }

    private func stretchHelp(_ stretch: FocusDayFold.Stretch, on date: Date) -> String {
        let minutes = stretch.end.timeIntervalSince(stretch.start)
        var text = "\(date.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day())) · "
            + "\((stretch.start..<stretch.end).formatted(date: .omitted, time: .shortened)) · "
            + "\(ListFocusReport.duration(minutes))\n\(stretch.title)"
        if stretch.isEstimated { text += "\nEstimated from when progress was saved" }
        return text
    }

    private var dateRange: String {
        guard let first = fold.days.first?.date, let last = fold.days.last?.date else { return "" }
        return "\(first.formatted(.dateTime.month(.abbreviated).day())) – \(last.formatted(.dateTime.month(.abbreviated).day()))"
    }

    private var accessibilitySummary: String {
        guard counted > 0 else { return "No focus in the last \(span.periodName)" }
        var parts = ["Focus over the last \(span.periodName), \(days(counted)) folded into one day"]
        if let start = fold.usualStart { parts.append("Usual start \(time(FocusDayFold.roundedMinute(start)))") }
        if let prime = fold.primeTime { parts.append("Prime time \(timeRange(prime))") }
        if let end = fold.usualWrapUp { parts.append("Usual wrap-up \(time(FocusDayFold.roundedMinute(end)))") }
        return parts.joined(separator: ". ")
    }

    private func days(_ count: Int) -> String { count == 1 ? "1 day" : "\(count) days" }

    private func time(_ minute: Int) -> String { FocusDayFold.time(minute) }

    private func timeRange(_ range: Range<Int>) -> String {
        (FocusDayFold.clockDate(range.lowerBound)..<FocusDayFold.clockDate(range.upperBound))
            .formatted(date: .omitted, time: .shortened)
    }

    private func hourLabel(_ minute: Int) -> String {
        FocusDayFold.clockDate(minute).formatted(.dateTime.hour())
    }
}
