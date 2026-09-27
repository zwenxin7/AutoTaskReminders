import AppKit
import SwiftUI

struct HoverWheelOption<Value: Hashable>: Identifiable {
    let value: Value
    let title: String

    var id: Value { value }
}

struct HoverWheelPosition: Equatable {
    let index: Int
    let offset: CGFloat
}

enum HoverWheelRules {
    static let expansionDelay: TimeInterval = 0.3
    static let collapseDelay: TimeInterval = 0.18
    static let rowHeight: CGFloat = 28
    static let visibleRowOffsets = Array(-2...2)

    static func wrappedIndex(_ index: Int, count: Int) -> Int {
        guard count > 0 else { return 0 }
        return ((index % count) + count) % count
    }

    static func steppedIndex(currentIndex: Int, delta: Int, count: Int) -> Int {
        wrappedIndex(currentIndex + delta, count: count)
    }

    static func normalizedMinutesSinceMidnight(_ minutes: Int) -> Int {
        wrappedIndex(minutes, count: 24 * 60)
    }

    static func durationTitle(minutes: Int) -> String {
        guard minutes >= 60 else { return "\(minutes) min" }
        let hours = minutes / 60
        let remainingMinutes = minutes % 60
        if remainingMinutes == 0 {
            return hours == 1 ? "1 hour" : "\(hours) hours"
        }
        return "\(hours)h \(remainingMinutes)m"
    }

    static func leadTimeTitle(minutes: Int) -> String {
        let boundedMinutes = max(minutes, 0)
        guard boundedMinutes > 0 else { return "At time" }
        let hours = boundedMinutes / 60
        let minutes = boundedMinutes % 60
        if hours == 0 { return "\(minutes) min before" }
        if minutes == 0 { return "\(hours) hr before" }
        return "\(hours) hr \(minutes) min before"
    }

    static func replacingDateComponents(
        in date: Date,
        year: Int? = nil,
        month: Int? = nil,
        day: Int? = nil,
        calendar: Calendar
    ) -> Date {
        let existing = calendar.dateComponents(
            [.year, .month, .day, .hour, .minute, .second],
            from: date
        )
        let resolvedYear = year ?? existing.year ?? 2001
        let resolvedMonth = min(max(month ?? existing.month ?? 1, 1), 12)
        let firstOfMonth = calendar.date(from: DateComponents(
            calendar: calendar,
            timeZone: calendar.timeZone,
            year: resolvedYear,
            month: resolvedMonth,
            day: 1
        )) ?? date
        let maximumDay = calendar.range(of: .day, in: .month, for: firstOfMonth)?.count ?? 28
        let resolvedDay = min(max(day ?? existing.day ?? 1, 1), maximumDay)
        return calendar.date(from: DateComponents(
            calendar: calendar,
            timeZone: calendar.timeZone,
            year: resolvedYear,
            month: resolvedMonth,
            day: resolvedDay,
            hour: existing.hour,
            minute: existing.minute,
            second: existing.second
        )) ?? date
    }

    static func continuousPosition(
        currentIndex: Int,
        currentOffset: CGFloat,
        delta: CGFloat,
        count: Int,
        wraps: Bool = true
    ) -> HoverWheelPosition {
        guard count > 0 else { return HoverWheelPosition(index: 0, offset: 0) }
        var nextOffset = currentOffset + delta
        var nextIndex = wraps
            ? wrappedIndex(currentIndex, count: count)
            : min(max(currentIndex, 0), count - 1)
        while nextOffset >= rowHeight {
            guard wraps || nextIndex > 0 else {
                nextOffset = min(nextOffset, rowHeight * 0.35)
                break
            }
            nextIndex = wraps
                ? wrappedIndex(nextIndex - 1, count: count)
                : nextIndex - 1
            nextOffset -= rowHeight
        }
        while nextOffset <= -rowHeight {
            guard wraps || nextIndex < count - 1 else {
                nextOffset = max(nextOffset, -rowHeight * 0.35)
                break
            }
            nextIndex = wraps
                ? wrappedIndex(nextIndex + 1, count: count)
                : nextIndex + 1
            nextOffset += rowHeight
        }
        return HoverWheelPosition(index: nextIndex, offset: nextOffset)
    }

    static func snappedPosition(
        currentIndex: Int,
        currentOffset: CGFloat,
        count: Int,
        wraps: Bool = true
    ) -> HoverWheelPosition {
        guard count > 0 else { return HoverWheelPosition(index: 0, offset: 0) }
        var nextIndex = wraps
            ? wrappedIndex(currentIndex, count: count)
            : min(max(currentIndex, 0), count - 1)
        var nextOffset = currentOffset
        if nextOffset > rowHeight / 2, wraps || nextIndex > 0 {
            nextIndex = wraps
                ? wrappedIndex(nextIndex - 1, count: count)
                : nextIndex - 1
            nextOffset -= rowHeight
        } else if nextOffset < -rowHeight / 2, wraps || nextIndex < count - 1 {
            nextIndex = wraps
                ? wrappedIndex(nextIndex + 1, count: count)
                : nextIndex + 1
            nextOffset += rowHeight
        }
        return HoverWheelPosition(index: nextIndex, offset: nextOffset)
    }
}

/// A compact value field that opens into an Apple Clock-style wheel after a
/// deliberate hover. Scrolling works immediately once the wheel is visible;
/// clicking remains available as a keyboard/accessibility-friendly fallback.
struct CompactHoverWheelPicker<Value: Hashable>: View {
    @Binding private var selection: Value

    private let options: [HoverWheelOption<Value>]
    private let compactWidth: CGFloat
    private let panelWidth: CGFloat
    private let accessibilityLabel: String

    @State private var isExpanded = false
    @State private var expansionWorkItem: DispatchWorkItem?
    @State private var collapseWorkItem: DispatchWorkItem?
    @State private var wheelOffset: CGFloat = 0

    init(
        selection: Binding<Value>,
        options: [HoverWheelOption<Value>],
        compactWidth: CGFloat = 126,
        panelWidth: CGFloat? = nil,
        accessibilityLabel: String
    ) {
        self._selection = selection
        self.options = options
        self.compactWidth = compactWidth
        self.panelWidth = panelWidth ?? max(compactWidth, 148)
        self.accessibilityLabel = accessibilityLabel
    }

    var body: some View {
        Button {
            setExpanded(!isExpanded)
        } label: {
            HStack(spacing: 6) {
                Text(selectedTitle)
                    .lineLimit(1)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 8, weight: .bold))
                    .foregroundColor(.textSecondary)
            }
            .font(.system(size: 13, weight: .medium, design: .rounded))
            .monospacedDigit()
            .foregroundColor(.textPrimary)
            .frame(width: compactWidth, height: 30)
            .background(Color.textSecondary.opacity(0.10))
            .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .stroke(Color.borderColor, lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
        .overlay {
            if isExpanded {
                wheelPanel
                    .transition(
                        .opacity.combined(
                            with: .scale(scale: 0.88, anchor: .center)
                        )
                    )
                    .zIndex(200)
            }
        }
        .frame(width: compactWidth, height: 30)
        .zIndex(isExpanded ? 200 : 0)
        .onHover(perform: handleHover)
        .onDisappear(perform: cancelScheduledChanges)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityLabel)
        .accessibilityValue(selectedTitle)
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: step(1)
            case .decrement: step(-1)
            @unknown default: break
            }
        }
    }

    private var wheelPanel: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.textSecondary.opacity(0.13))
                .frame(height: 30)
                .padding(.horizontal, 8)

            VStack(spacing: 0) {
                ForEach(HoverWheelRules.visibleRowOffsets, id: \.self) { offset in
                    Text(title(at: offset))
                        .font(.system(size: 16, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .foregroundColor(.textPrimary)
                        .opacity(opacity(for: offset))
                        .frame(maxWidth: .infinity)
                        .frame(height: HoverWheelRules.rowHeight)
                }
            }
            .offset(y: wheelOffset)

            ContinuousScrollWheelCaptureView(
                onScroll: scrollContinuously,
                onScrollEnded: finishContinuousScroll
            )
                .contentShape(Rectangle())
        }
        .frame(width: panelWidth, height: 148)
        .background(Color.cardBackground)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(Color.borderColor, lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.28), radius: 14, x: 0, y: 8)
        .mask(
            LinearGradient(
                colors: [.clear, .black, .black, .black, .clear],
                startPoint: .top,
                endPoint: .bottom
            )
        )
        .onHover(perform: handleHover)
    }

    private var selectedIndex: Int {
        options.firstIndex(where: { $0.value == selection }) ?? 0
    }

    private var selectedTitle: String {
        options.first(where: { $0.value == selection })?.title
            ?? options.first?.title
            ?? "—"
    }

    private func title(at offset: Int) -> String {
        guard !options.isEmpty else { return "—" }
        let index = selectedIndex + offset
        guard options.indices.contains(index) else { return "" }
        return options[index].title
    }

    private func opacity(for offset: Int) -> Double {
        let position = CGFloat(offset) + wheelOffset / HoverWheelRules.rowHeight
        let distance = abs(position)
        if distance <= 1 {
            return 1 - Double(distance) * 0.42
        }
        return max(0.16, 0.58 - Double(distance - 1) * 0.34)
    }

    private func step(_ delta: Int) {
        guard !options.isEmpty, delta != 0 else { return }
        let nextIndex = min(max(selectedIndex + delta, 0), options.count - 1)
        guard nextIndex != selectedIndex else { return }
        var transaction = Transaction()
        transaction.animation = nil
        withTransaction(transaction) {
            selection = options[nextIndex].value
            wheelOffset = delta > 0
                ? -HoverWheelRules.rowHeight
                : HoverWheelRules.rowHeight
        }
        withAnimation(.interactiveSpring(response: 0.24, dampingFraction: 0.86)) {
            wheelOffset = 0
        }
    }

    private func scrollContinuously(_ delta: CGFloat) {
        guard !options.isEmpty, delta != 0 else { return }
        let position = HoverWheelRules.continuousPosition(
            currentIndex: selectedIndex,
            currentOffset: wheelOffset,
            delta: delta,
            count: options.count,
            wraps: false
        )

        var transaction = Transaction()
        transaction.animation = nil
        withTransaction(transaction) {
            selection = options[position.index].value
            wheelOffset = position.offset
        }
    }

    private func finishContinuousScroll() {
        guard !options.isEmpty else { return }
        let position = HoverWheelRules.snappedPosition(
            currentIndex: selectedIndex,
            currentOffset: wheelOffset,
            count: options.count,
            wraps: false
        )
        selection = options[position.index].value
        wheelOffset = position.offset
        withAnimation(.interactiveSpring(response: 0.26, dampingFraction: 0.88)) {
            wheelOffset = 0
        }
    }

    private func handleHover(_ hovering: Bool) {
        if hovering {
            collapseWorkItem?.cancel()
            guard !isExpanded else { return }
            expansionWorkItem?.cancel()
            let workItem = DispatchWorkItem { setExpanded(true) }
            expansionWorkItem = workItem
            DispatchQueue.main.asyncAfter(
                deadline: .now() + HoverWheelRules.expansionDelay,
                execute: workItem
            )
        } else {
            expansionWorkItem?.cancel()
            guard isExpanded else { return }
            collapseWorkItem?.cancel()
            let workItem = DispatchWorkItem { setExpanded(false) }
            collapseWorkItem = workItem
            DispatchQueue.main.asyncAfter(
                deadline: .now() + HoverWheelRules.collapseDelay,
                execute: workItem
            )
        }
    }

    private func setExpanded(_ expanded: Bool) {
        withAnimation(.spring(response: 0.24, dampingFraction: 0.88)) {
            isExpanded = expanded
        }
    }

    private func cancelScheduledChanges() {
        expansionWorkItem?.cancel()
        collapseWorkItem?.cancel()
    }
}

struct CompactHoverTimeWheel: View {
    @Binding private var minutesSinceMidnight: Int

    private let compactWidth: CGFloat
    private let accessibilityLabel: String

    @State private var isExpanded = false
    @State private var expansionWorkItem: DispatchWorkItem?
    @State private var collapseWorkItem: DispatchWorkItem?

    init(
        minutesSinceMidnight: Binding<Int>,
        compactWidth: CGFloat = 96,
        accessibilityLabel: String
    ) {
        self._minutesSinceMidnight = minutesSinceMidnight
        self.compactWidth = compactWidth
        self.accessibilityLabel = accessibilityLabel
    }

    var body: some View {
        Button {
            setExpanded(!isExpanded)
        } label: {
            HStack(spacing: 6) {
                Text(formattedTime)
                    .monospacedDigit()
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 8, weight: .bold))
                    .foregroundColor(.textSecondary)
            }
            .font(.system(size: 14, weight: .medium, design: .rounded))
            .foregroundColor(.textPrimary)
            .frame(width: compactWidth, height: 30)
            .background(Color.textSecondary.opacity(0.10))
            .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .stroke(Color.borderColor, lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
        .overlay {
            if isExpanded {
                timePanel
                    .transition(
                        .opacity.combined(
                            with: .scale(scale: 0.88, anchor: .center)
                        )
                    )
                    .zIndex(200)
            }
        }
        .frame(width: compactWidth, height: 30)
        .zIndex(isExpanded ? 200 : 0)
        .onHover(perform: handleHover)
        .onDisappear(perform: cancelScheduledChanges)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityLabel)
        .accessibilityValue(formattedTime)
    }

    private var timePanel: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.textSecondary.opacity(0.13))
                .frame(height: 30)
                .padding(.horizontal, 8)

            HStack(spacing: 0) {
                ContinuousIntegerWheelColumn(
                    value: hourBinding,
                    range: 0...23,
                    wraps: true,
                    width: 67,
                    title: { String(format: "%02d", $0) }
                )
                Text(":")
                    .font(.system(size: 16, weight: .bold, design: .rounded))
                    .foregroundColor(.textPrimary)
                    .frame(width: 14)
                ContinuousIntegerWheelColumn(
                    value: minuteBinding,
                    range: 0...59,
                    wraps: true,
                    width: 67,
                    title: { String(format: "%02d", $0) }
                )
            }
        }
        .frame(width: 164, height: 148)
        .background(Color.cardBackground)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(Color.borderColor, lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.28), radius: 14, x: 0, y: 8)
        .mask(
            LinearGradient(
                colors: [.clear, .black, .black, .black, .clear],
                startPoint: .top,
                endPoint: .bottom
            )
        )
        .onHover(perform: handleHover)
    }

    private var normalizedMinutes: Int {
        HoverWheelRules.normalizedMinutesSinceMidnight(minutesSinceMidnight)
    }

    private var hour: Int { normalizedMinutes / 60 }
    private var minute: Int { normalizedMinutes % 60 }
    private var formattedTime: String { String(format: "%02d:%02d", hour, minute) }

    private var hourBinding: Binding<Int> {
        Binding(
            get: { hour },
            set: { minutesSinceMidnight = $0 * 60 + minute }
        )
    }

    private var minuteBinding: Binding<Int> {
        Binding(
            get: { minute },
            set: { minutesSinceMidnight = hour * 60 + $0 }
        )
    }

    private func handleHover(_ hovering: Bool) {
        if hovering {
            collapseWorkItem?.cancel()
            guard !isExpanded else { return }
            expansionWorkItem?.cancel()
            let workItem = DispatchWorkItem { setExpanded(true) }
            expansionWorkItem = workItem
            DispatchQueue.main.asyncAfter(
                deadline: .now() + HoverWheelRules.expansionDelay,
                execute: workItem
            )
        } else {
            expansionWorkItem?.cancel()
            guard isExpanded else { return }
            collapseWorkItem?.cancel()
            let workItem = DispatchWorkItem { setExpanded(false) }
            collapseWorkItem = workItem
            DispatchQueue.main.asyncAfter(
                deadline: .now() + HoverWheelRules.collapseDelay,
                execute: workItem
            )
        }
    }

    private func setExpanded(_ expanded: Bool) {
        withAnimation(.spring(response: 0.24, dampingFraction: 0.88)) {
            isExpanded = expanded
        }
    }

    private func cancelScheduledChanges() {
        expansionWorkItem?.cancel()
        collapseWorkItem?.cancel()
    }
}

struct CompactHoverDateWheel: View {
    @Binding private var date: Date

    private let calendar: Calendar
    private let yearRange: ClosedRange<Int>
    private let compactWidth: CGFloat
    private let accessibilityLabel: String

    @State private var isExpanded = false
    @State private var expansionWorkItem: DispatchWorkItem?
    @State private var collapseWorkItem: DispatchWorkItem?

    init(
        date: Binding<Date>,
        calendar: Calendar = .autoupdatingCurrent,
        compactWidth: CGFloat = 132,
        accessibilityLabel: String
    ) {
        self._date = date
        self.calendar = calendar
        let currentYear = calendar.component(.year, from: Date())
        let selectedYear = calendar.component(.year, from: date.wrappedValue)
        self.yearRange = min(currentYear, selectedYear)...max(currentYear + 20, selectedYear)
        self.compactWidth = compactWidth
        self.accessibilityLabel = accessibilityLabel
    }

    var body: some View {
        Button {
            setExpanded(!isExpanded)
        } label: {
            HStack(spacing: 6) {
                Text(date.formatted(date: .numeric, time: .omitted))
                    .lineLimit(1)
                    .monospacedDigit()
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 8, weight: .bold))
                    .foregroundColor(.textSecondary)
            }
            .font(.system(size: 13, weight: .medium, design: .rounded))
            .foregroundColor(.textPrimary)
            .frame(width: compactWidth, height: 30)
            .background(Color.textSecondary.opacity(0.10))
            .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .stroke(Color.borderColor, lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
        .overlay {
            if isExpanded {
                datePanel
                    .transition(
                        .opacity.combined(
                            with: .scale(scale: 0.88, anchor: .center)
                        )
                    )
                    .zIndex(200)
            }
        }
        .frame(width: compactWidth, height: 30)
        .zIndex(isExpanded ? 200 : 0)
        .onHover(perform: handleHover)
        .onDisappear(perform: cancelScheduledChanges)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityLabel)
        .accessibilityValue(date.formatted(date: .long, time: .omitted))
    }

    private var datePanel: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.textSecondary.opacity(0.13))
                .frame(height: 30)
                .padding(.horizontal, 8)

            HStack(spacing: 2) {
                ContinuousIntegerWheelColumn(
                    value: monthBinding,
                    range: 1...12,
                    wraps: false,
                    width: 54,
                    title: { String(format: "%02d", $0) }
                )
                Text("/")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundColor(.textSecondary)
                ContinuousIntegerWheelColumn(
                    value: dayBinding,
                    range: dayRange,
                    wraps: false,
                    width: 54,
                    title: { String(format: "%02d", $0) }
                )
                Text("/")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundColor(.textSecondary)
                ContinuousIntegerWheelColumn(
                    value: yearBinding,
                    range: yearRange,
                    wraps: false,
                    width: 76,
                    title: { "\($0)" }
                )
            }
        }
        .frame(width: 250, height: 148)
        .background(Color.cardBackground)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(Color.borderColor, lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.28), radius: 14, x: 0, y: 8)
        .mask(
            LinearGradient(
                colors: [.clear, .black, .black, .black, .clear],
                startPoint: .top,
                endPoint: .bottom
            )
        )
        .onHover(perform: handleHover)
    }

    private var components: DateComponents {
        calendar.dateComponents([.year, .month, .day], from: date)
    }

    private var dayRange: ClosedRange<Int> {
        1...(calendar.range(of: .day, in: .month, for: date)?.count ?? 28)
    }

    private var monthBinding: Binding<Int> {
        Binding(
            get: { components.month ?? 1 },
            set: {
                date = HoverWheelRules.replacingDateComponents(
                    in: date,
                    month: $0,
                    calendar: calendar
                )
            }
        )
    }

    private var dayBinding: Binding<Int> {
        Binding(
            get: { components.day ?? 1 },
            set: {
                date = HoverWheelRules.replacingDateComponents(
                    in: date,
                    day: $0,
                    calendar: calendar
                )
            }
        )
    }

    private var yearBinding: Binding<Int> {
        Binding(
            get: { components.year ?? yearRange.lowerBound },
            set: {
                date = HoverWheelRules.replacingDateComponents(
                    in: date,
                    year: $0,
                    calendar: calendar
                )
            }
        )
    }

    private func handleHover(_ hovering: Bool) {
        if hovering {
            collapseWorkItem?.cancel()
            guard !isExpanded else { return }
            expansionWorkItem?.cancel()
            let workItem = DispatchWorkItem { setExpanded(true) }
            expansionWorkItem = workItem
            DispatchQueue.main.asyncAfter(
                deadline: .now() + HoverWheelRules.expansionDelay,
                execute: workItem
            )
        } else {
            expansionWorkItem?.cancel()
            guard isExpanded else { return }
            collapseWorkItem?.cancel()
            let workItem = DispatchWorkItem { setExpanded(false) }
            collapseWorkItem = workItem
            DispatchQueue.main.asyncAfter(
                deadline: .now() + HoverWheelRules.collapseDelay,
                execute: workItem
            )
        }
    }

    private func setExpanded(_ expanded: Bool) {
        withAnimation(.spring(response: 0.24, dampingFraction: 0.88)) {
            isExpanded = expanded
        }
    }

    private func cancelScheduledChanges() {
        expansionWorkItem?.cancel()
        collapseWorkItem?.cancel()
    }
}

struct CompactHoverDurationWheel: View {
    @Binding private var totalMinutes: Int

    enum LabelStyle {
        case leadTime
        case duration
    }

    private let minimumMinutes: Int
    private let maximumMinutes: Int
    private let compactWidth: CGFloat
    private let accessibilityLabel: String
    private let labelStyle: LabelStyle

    @State private var isExpanded = false
    @State private var expansionWorkItem: DispatchWorkItem?
    @State private var collapseWorkItem: DispatchWorkItem?

    init(
        totalMinutes: Binding<Int>,
        minimumMinutes: Int = 0,
        maximumMinutes: Int = 10_080,
        compactWidth: CGFloat = 164,
        labelStyle: LabelStyle = .leadTime,
        accessibilityLabel: String
    ) {
        self._totalMinutes = totalMinutes
        let normalizedMinimum = max(minimumMinutes, 0)
        self.minimumMinutes = normalizedMinimum
        self.maximumMinutes = max(maximumMinutes, normalizedMinimum)
        self.compactWidth = compactWidth
        self.labelStyle = labelStyle
        self.accessibilityLabel = accessibilityLabel
    }

    var body: some View {
        Button {
            setExpanded(!isExpanded)
        } label: {
            HStack(spacing: 6) {
                Text(compactTitle)
                    .lineLimit(1)
                    .monospacedDigit()
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 8, weight: .bold))
                    .foregroundColor(.textSecondary)
            }
            .font(.system(size: 13, weight: .medium, design: .rounded))
            .foregroundColor(.textPrimary)
            .frame(width: compactWidth, height: 30)
            .background(Color.textSecondary.opacity(0.10))
            .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .stroke(Color.borderColor, lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
        .overlay {
            if isExpanded {
                durationPanel
                    .transition(
                        .opacity.combined(
                            with: .scale(scale: 0.88, anchor: .center)
                        )
                    )
                    .zIndex(200)
            }
        }
        .frame(width: compactWidth, height: 30)
        .zIndex(isExpanded ? 200 : 0)
        .onHover(perform: handleHover)
        .onDisappear(perform: cancelScheduledChanges)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityLabel)
        .accessibilityValue(compactTitle)
    }

    private var durationPanel: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.textSecondary.opacity(0.13))
                .frame(height: 30)
                .padding(.horizontal, 8)

            HStack(spacing: 4) {
                ContinuousIntegerWheelColumn(
                    value: hoursBinding,
                    range: (minimumMinutes / 60)...(maximumMinutes / 60),
                    wraps: false,
                    width: 58,
                    title: { "\($0)" }
                )
                Text("hr")
                    .font(.system(size: 13, weight: .semibold, design: .rounded))
                    .foregroundColor(.textPrimary)
                    .frame(width: 20)

                ContinuousIntegerWheelColumn(
                    value: minutesBinding,
                    range: minuteRange,
                    wraps: false,
                    width: 52,
                    title: { String(format: "%02d", $0) }
                )
                Text("min")
                    .font(.system(size: 13, weight: .semibold, design: .rounded))
                    .foregroundColor(.textPrimary)
                    .frame(width: 26)
            }
        }
        .frame(width: 214, height: 148)
        .background(Color.cardBackground)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(Color.borderColor, lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.28), radius: 14, x: 0, y: 8)
        .mask(
            LinearGradient(
                colors: [.clear, .black, .black, .black, .clear],
                startPoint: .top,
                endPoint: .bottom
            )
        )
        .onHover(perform: handleHover)
    }

    private var boundedMinutes: Int {
        min(max(totalMinutes, minimumMinutes), maximumMinutes)
    }

    private var hours: Int { boundedMinutes / 60 }
    private var minutes: Int { boundedMinutes % 60 }
    private var compactTitle: String {
        switch labelStyle {
        case .leadTime:
            return HoverWheelRules.leadTimeTitle(minutes: boundedMinutes)
        case .duration:
            return HoverWheelRules.durationTitle(minutes: boundedMinutes)
        }
    }
    private var minuteRange: ClosedRange<Int> {
        let lowerBound = hours == minimumMinutes / 60 ? minimumMinutes % 60 : 0
        let upperBound = hours == maximumMinutes / 60 ? maximumMinutes % 60 : 59
        return lowerBound...max(lowerBound, upperBound)
    }

    private var hoursBinding: Binding<Int> {
        Binding(
            get: { hours },
            set: { newHours in
                totalMinutes = min(
                    max(newHours * 60 + minutes, minimumMinutes),
                    maximumMinutes
                )
            }
        )
    }

    private var minutesBinding: Binding<Int> {
        Binding(
            get: { minutes },
            set: { newMinutes in
                totalMinutes = min(
                    max(hours * 60 + newMinutes, minimumMinutes),
                    maximumMinutes
                )
            }
        )
    }

    private func handleHover(_ hovering: Bool) {
        if hovering {
            collapseWorkItem?.cancel()
            guard !isExpanded else { return }
            expansionWorkItem?.cancel()
            let workItem = DispatchWorkItem { setExpanded(true) }
            expansionWorkItem = workItem
            DispatchQueue.main.asyncAfter(
                deadline: .now() + HoverWheelRules.expansionDelay,
                execute: workItem
            )
        } else {
            expansionWorkItem?.cancel()
            guard isExpanded else { return }
            collapseWorkItem?.cancel()
            let workItem = DispatchWorkItem { setExpanded(false) }
            collapseWorkItem = workItem
            DispatchQueue.main.asyncAfter(
                deadline: .now() + HoverWheelRules.collapseDelay,
                execute: workItem
            )
        }
    }

    private func setExpanded(_ expanded: Bool) {
        withAnimation(.spring(response: 0.24, dampingFraction: 0.88)) {
            isExpanded = expanded
        }
    }

    private func cancelScheduledChanges() {
        expansionWorkItem?.cancel()
        collapseWorkItem?.cancel()
    }
}

private struct ContinuousIntegerWheelColumn: View {
    @Binding var value: Int
    let range: ClosedRange<Int>
    let wraps: Bool
    let width: CGFloat
    let title: (Int) -> String

    @State private var wheelOffset: CGFloat = 0

    var body: some View {
        ZStack {
            VStack(spacing: 0) {
                ForEach(HoverWheelRules.visibleRowOffsets, id: \.self) { rowOffset in
                    Text(titleForRow(rowOffset))
                        .font(.system(size: 17, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .foregroundColor(.textPrimary)
                        .opacity(opacity(for: rowOffset))
                        .frame(maxWidth: .infinity)
                        .frame(height: HoverWheelRules.rowHeight)
                }
            }
            .offset(y: wheelOffset)

            ContinuousScrollWheelCaptureView(
                onScroll: scrollContinuously,
                onScrollEnded: finishContinuousScroll
            )
            .contentShape(Rectangle())
        }
        .frame(width: width, height: 148)
    }

    private var count: Int { range.upperBound - range.lowerBound + 1 }
    private var selectedIndex: Int {
        min(max(value - range.lowerBound, 0), count - 1)
    }

    private func titleForRow(_ offset: Int) -> String {
        let rawIndex = selectedIndex + offset
        let index: Int
        if wraps {
            index = HoverWheelRules.wrappedIndex(rawIndex, count: count)
        } else {
            guard (0..<count).contains(rawIndex) else { return "" }
            index = rawIndex
        }
        return title(range.lowerBound + index)
    }

    private func opacity(for offset: Int) -> Double {
        let position = CGFloat(offset) + wheelOffset / HoverWheelRules.rowHeight
        let distance = abs(position)
        if distance <= 1 {
            return 1 - Double(distance) * 0.42
        }
        return max(0.16, 0.58 - Double(distance - 1) * 0.34)
    }

    private func scrollContinuously(_ delta: CGFloat) {
        guard delta != 0 else { return }
        let position = HoverWheelRules.continuousPosition(
            currentIndex: selectedIndex,
            currentOffset: wheelOffset,
            delta: delta,
            count: count,
            wraps: wraps
        )
        var transaction = Transaction()
        transaction.animation = nil
        withTransaction(transaction) {
            value = range.lowerBound + position.index
            wheelOffset = position.offset
        }
    }

    private func finishContinuousScroll() {
        let position = HoverWheelRules.snappedPosition(
            currentIndex: selectedIndex,
            currentOffset: wheelOffset,
            count: count,
            wraps: wraps
        )
        var transaction = Transaction()
        transaction.animation = nil
        withTransaction(transaction) {
            value = range.lowerBound + position.index
            wheelOffset = position.offset
        }
        withAnimation(.interactiveSpring(response: 0.26, dampingFraction: 0.88)) {
            wheelOffset = 0
        }
    }
}

private struct ContinuousScrollWheelCaptureView: NSViewRepresentable {
    let onScroll: (CGFloat) -> Void
    let onScrollEnded: () -> Void

    func makeNSView(context: Context) -> ContinuousScrollWheelCaptureNSView {
        let view = ContinuousScrollWheelCaptureNSView()
        view.onScroll = onScroll
        view.onScrollEnded = onScrollEnded
        return view
    }

    func updateNSView(_ nsView: ContinuousScrollWheelCaptureNSView, context: Context) {
        nsView.onScroll = onScroll
        nsView.onScrollEnded = onScrollEnded
    }
}

private final class ContinuousScrollWheelCaptureNSView: NSView {
    var onScroll: ((CGFloat) -> Void)?
    var onScrollEnded: (() -> Void)?
    private var scrollEndWorkItem: DispatchWorkItem?

    override var acceptsFirstResponder: Bool { true }

    override func scrollWheel(with event: NSEvent) {
        let multiplier: CGFloat = event.hasPreciseScrollingDeltas ? 1 : 10
        let delta = event.scrollingDeltaY * multiplier
        guard delta != 0 else { return }

        onScroll?(delta)
        scrollEndWorkItem?.cancel()
        let workItem = DispatchWorkItem { [weak self] in
            self?.onScrollEnded?()
        }
        scrollEndWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.11, execute: workItem)
    }

    deinit {
        scrollEndWorkItem?.cancel()
    }
}
