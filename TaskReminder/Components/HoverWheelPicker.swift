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
    static let rowHeight: CGFloat = 26
    static let fieldHeight: CGFloat = 28
    static let panelHeight: CGFloat = 88
    static let contentHeight: CGFloat = 78
    // Buffer offscreen rows so continuous scrolling never exposes an empty edge.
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

    static func exactTimeMinutes(_ text: String) -> Int? {
        let parts = text.trimmingCharacters(in: .whitespacesAndNewlines)
            .split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2,
              parts.allSatisfy({ !$0.isEmpty && $0.allSatisfy(\.isNumber) }),
              let hour = Int(parts[0]), (0...23).contains(hour),
              let minute = Int(parts[1]), (0...59).contains(minute) else { return nil }
        return hour * 60 + minute
    }

    static func exactDateTitle(_ date: Date, calendar: Calendar) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 2001, parts.month ?? 1, parts.day ?? 1)
    }

    static func exactDate(_ text: String, preserving date: Date, calendar: Calendar) -> Date? {
        let parts = text.trimmingCharacters(in: .whitespacesAndNewlines)
            .split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 3,
              parts.allSatisfy({ !$0.isEmpty && $0.allSatisfy(\.isNumber) }),
              let year = Int(parts[0]), (1...9999).contains(year),
              let month = Int(parts[1]), (1...12).contains(month),
              let day = Int(parts[2]), (1...31).contains(day) else { return nil }
        let result = replacingDateComponents(in: date, year: year, month: month, day: day, calendar: calendar)
        let actual = calendar.dateComponents([.year, .month, .day], from: result)
        guard actual.year == year, actual.month == month, actual.day == day else { return nil }
        return result
    }

    static func exactOption<Value>(_ text: String, options: [HoverWheelOption<Value>]) -> Value? {
        let input = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return options.first { $0.title == input || String(describing: $0.value) == input }?.value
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

private struct HoverWheelFontKey: EnvironmentKey {
    static let defaultValue = Font.system(size: 12, weight: .medium, design: .rounded)
}

extension EnvironmentValues {
    var hoverWheelFont: Font {
        get { self[HoverWheelFontKey.self] }
        set { self[HoverWheelFontKey.self] = newValue }
    }
}

/// Shared field/overlay lifecycle keeps every picker equally compact and editable.
private struct HoverWheelField<Content: View>: View {
    @Environment(\.hoverWheelFont) private var fieldFont
    let title: String
    let compactWidth: CGFloat
    let panelWidth: CGFloat
    var panelAlignment: Alignment = .center
    var showsAdjustmentPanel = true
    let accessibilityLabel: String
    let exactValue: () -> String
    let exactHint: String
    let onExactSubmit: (String) -> Bool
    let onStep: (Int) -> Void
    @ViewBuilder let wheel: (@escaping () -> Void, @escaping () -> Void, @escaping (Bool) -> Void) -> Content

    @State private var isExpanded = false
    @State private var isEditing = false
    @State private var draft = ""
    @State private var invalidInput = false
    @State private var expansionWorkItem: DispatchWorkItem?
    @State private var collapseWorkItem: DispatchWorkItem?
    @State private var compactScrollOffset: CGFloat = 0
    @State private var fieldHovered = false
    @State private var panelHovered = false
    @State private var isInteracting = false
    @FocusState private var editorFocused: Bool

    var body: some View {
        Group {
            if isEditing {
                TextField(exactHint, text: $draft)
                    .textFieldStyle(.plain)
                    .padding(.horizontal, 6)
                    .focused($editorFocused)
                    .onSubmit { finishEditing() }
                    .onExitCommand { cancelEditing() }
                    .onChange(of: editorFocused) { focused in
                        if !focused && isEditing { finishEditing(cancelInvalid: true) }
                    }
                    .help(exactHint + ". Return to save; Escape to cancel.")
                    .accessibilityLabel("Exact \(accessibilityLabel)")
                    .accessibilityHint(invalidInput ? "Invalid value. \(exactHint)" : exactHint)
            } else {
                Button(action: beginEditing) {
                    HStack(spacing: 5) {
                        Text(title).lineLimit(1).monospacedDigit()
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.system(size: 8, weight: .bold))
                            .foregroundColor(.textSecondary)
                            .opacity(fieldHovered || panelHovered || isExpanded ? 1 : 0)
                    }
                    .frame(width: compactWidth, height: HoverWheelRules.fieldHeight)
                }
                .buttonStyle(.plain)
                .overlay {
                    ContinuousScrollWheelCaptureView(
                        onScroll: scrollCompactField,
                        onScrollEnded: finishCompactScroll,
                        onClick: beginEditing,
                        onStep: onStep, onCancel: { setExpanded(false) }
                    )
                    .accessibilityHidden(true)
                }
                .help("Hover and scroll to adjust. Click to enter an exact value.")
                .accessibilityLabel(accessibilityLabel)
                .accessibilityValue(title)
                .accessibilityAdjustableAction { direction in
                    switch direction {
                    case .increment: onStep(1)
                    case .decrement: onStep(-1)
                    @unknown default: break
                    }
                }
            }
        }
        .font(fieldFont)
        .monospacedDigit()
        .foregroundColor(.textPrimary)
        .frame(width: compactWidth, height: HoverWheelRules.fieldHeight)
        .background(Color.textSecondary.opacity(0.10))
        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .stroke(invalidInput ? Color.primaryRed : Color.borderColor, lineWidth: 1)
        )
        .overlay(alignment: panelAlignment) {
            if isExpanded && !isEditing {
                wheel(beginEditing, { setExpanded(false) }, setInteracting)
                    .frame(width: panelWidth, height: HoverWheelRules.panelHeight)
                    .background(alignment: .center) {
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .fill(Color.textSecondary.opacity(0.13))
                            .frame(height: HoverWheelRules.fieldHeight)
                            .padding(.horizontal, 5)
                    }
                    .background(Color.cardBackground)
                    .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .stroke(Color.borderColor, lineWidth: 1)
                    )
                    .shadow(color: .black.opacity(0.24), radius: 8, x: 0, y: 4)
                    .onHover { handleHover($0, panel: true) }
                    .onExitCommand { setExpanded(false) }
                    .transition(.opacity)
                    .zIndex(200)
            }
        }
        .zIndex(isExpanded || isEditing ? 200 : 0)
        .onHover { handleHover($0, panel: false) }
        .onDisappear {
            cancelScheduledChanges()
            isExpanded = false
            compactScrollOffset = 0
        }
    }

    private func beginEditing() {
        cancelScheduledChanges()
        setExpanded(false)
        compactScrollOffset = 0
        draft = exactValue()
        invalidInput = false
        isEditing = true
        editorFocused = true
    }

    private func finishEditing(cancelInvalid: Bool = false) {
        guard isEditing else { return }
        if onExactSubmit(draft) { cancelEditing() }
        else if cancelInvalid { cancelEditing() }
        else { invalidInput = true; editorFocused = true }
    }

    private func cancelEditing() {
        isEditing = false
        invalidInput = false
        editorFocused = false
    }

    private func scrollCompactField(_ delta: CGFloat) {
        guard !isEditing else { return }
        if showsAdjustmentPanel { setExpanded(true) }
        compactScrollOffset += delta
        while abs(compactScrollOffset) >= HoverWheelRules.rowHeight {
            let direction = compactScrollOffset > 0 ? -1 : 1
            onStep(direction)
            compactScrollOffset += CGFloat(direction) * HoverWheelRules.rowHeight
        }
    }

    private func finishCompactScroll() {
        if abs(compactScrollOffset) > HoverWheelRules.rowHeight / 2 {
            onStep(compactScrollOffset > 0 ? -1 : 1)
        }
        compactScrollOffset = 0
    }

    private func handleHover(_ hovering: Bool, panel: Bool) {
        if panel { panelHovered = hovering } else { fieldHovered = hovering }
        scheduleHoverChange()
    }

    private func setInteracting(_ interacting: Bool) {
        isInteracting = interacting
        scheduleHoverChange()
    }

    private func scheduleHoverChange() {
        cancelScheduledChanges()
        // A drag can leave the small popup; keep it mounted until release/cancellation.
        guard showsAdjustmentPanel, !isEditing, !isInteracting else { return }
        if fieldHovered || panelHovered {
            guard !isExpanded else { return }
            let work = DispatchWorkItem { setExpanded(true) }
            expansionWorkItem = work
            DispatchQueue.main.asyncAfter(deadline: .now() + HoverWheelRules.expansionDelay, execute: work)
        } else {
            let work = DispatchWorkItem { setExpanded(false) }
            collapseWorkItem = work
            DispatchQueue.main.asyncAfter(deadline: .now() + HoverWheelRules.collapseDelay, execute: work)
        }
    }

    private func setExpanded(_ expanded: Bool) {
        guard !isEditing || !expanded else { return }
        cancelScheduledChanges()
        withAnimation(.easeOut(duration: 0.12)) { isExpanded = expanded }
    }

    private func cancelScheduledChanges() {
        expansionWorkItem?.cancel()
        collapseWorkItem?.cancel()
    }
}

struct CompactHoverWheelPicker<Value: Hashable>: View {
    @Binding private var selection: Value
    private let options: [HoverWheelOption<Value>]
    private let compactWidth: CGFloat
    private let showsAdjustmentPanel: Bool
    private let accessibilityLabel: String
    private let compactTitle: String?
    private let panelAlignment: Alignment
    private let onSelectionChange: () -> Void

    init(selection: Binding<Value>, options: [HoverWheelOption<Value>], compactWidth: CGFloat = 126, showsAdjustmentPanel: Bool = true,
         accessibilityLabel: String, compactTitle: String? = nil, panelAlignment: Alignment = .center,
         onSelectionChange: @escaping () -> Void = {}) {
        self._selection = selection
        self.options = options
        self.compactWidth = compactWidth
        self.showsAdjustmentPanel = showsAdjustmentPanel
        self.accessibilityLabel = accessibilityLabel
        self.compactTitle = compactTitle
        self.panelAlignment = panelAlignment
        self.onSelectionChange = onSelectionChange
    }

    var body: some View {
        HoverWheelField(
            title: compactTitle ?? selectedTitle, compactWidth: compactWidth,
            panelWidth: panelWidth, panelAlignment: panelAlignment, showsAdjustmentPanel: showsAdjustmentPanel, accessibilityLabel: accessibilityLabel,
            exactValue: { (selection as? Int).map(String.init) ?? selectedTitle }, exactHint: "Enter a listed value",
            onExactSubmit: { text in
                guard let value = HoverWheelRules.exactOption(text, options: options) else { return false }
                // The custom-deadline picker also selects its range when edited precisely.
                onSelectionChange()
                selection = value
                return true
            },
            onStep: step
        ) { edit, dismiss, interacting in
            ContinuousIntegerWheelColumn(
                value: Binding(get: { selectedIndex }, set: { if options.indices.contains($0) { select(options[$0].value) } }),
                range: 0...max(options.count - 1, 0), wraps: false, width: panelWidth - 16,
                accessibilityLabel: accessibilityLabel, title: { options.indices.contains($0) ? options[$0].title : "—" },
                onPreciseEdit: edit, onDismiss: dismiss, onInteractionChange: interacting
            )
        }
    }

    private var selectedIndex: Int { options.firstIndex { $0.value == selection } ?? 0 }
    private var selectedTitle: String { options.first { $0.value == selection }?.title ?? options.first?.title ?? "—" }
    private var panelWidth: CGFloat {
        // Single-value counters stay small; longer labels retain their full text.
        let font = NSFont.monospacedDigitSystemFont(ofSize: 15, weight: .semibold)
        return max(86, ceil(options.map { ($0.title as NSString).size(withAttributes: [.font: font]).width }.max() ?? 0) + 20)
    }
    private func select(_ value: Value) {
        guard selection != value else { return }
        onSelectionChange()
        selection = value
    }
    private func step(_ delta: Int) {
        guard !options.isEmpty else { return }
        select(options[min(max(selectedIndex + delta, 0), options.count - 1)].value)
    }
}

/// Optional deadline time retains all-day intent until an explicit edit or scroll.
struct CompactHoverOptionalTimeWheel: View {
    @Binding var minutesSinceMidnight: Int?
    var compactWidth: CGFloat = 76
    let accessibilityLabel: String

    private var title: String {
        minutesSinceMidnight.map { String(format: "%02d:%02d", $0 / 60, $0 % 60) } ?? "All day"
    }

    var body: some View {
        HoverWheelField(title: title, compactWidth: compactWidth, panelWidth: compactWidth,
            showsAdjustmentPanel: false, accessibilityLabel: accessibilityLabel,
            exactValue: { minutesSinceMidnight == nil ? "" : title }, exactHint: "HH:mm; blank for all day",
            onExactSubmit: { text in
                if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    minutesSinceMidnight = nil
                    return true
                }
                guard let value = HoverWheelRules.exactTimeMinutes(text) else { return false }
                minutesSinceMidnight = value
                return true
            }, onStep: { delta in
                minutesSinceMidnight = minutesSinceMidnight.map {
                    HoverWheelRules.normalizedMinutesSinceMidnight($0 + delta)
                } ?? DueDateEditorRules.defaultReminderHour * 60
            }
        ) { _, _, _ in EmptyView() }
    }
}

struct CompactHoverTimeWheel: View {
    @Binding private var minutesSinceMidnight: Int
    private let compactWidth: CGFloat
    private let accessibilityLabel: String
    private let minuteStep: Int
    private let showsAdjustmentPanel: Bool
    private let panelAlignment: Alignment

    init(minutesSinceMidnight: Binding<Int>, compactWidth: CGFloat = 96, minuteStep: Int = 1, showsAdjustmentPanel: Bool = true,
         panelAlignment: Alignment = .center, accessibilityLabel: String) {
        self._minutesSinceMidnight = minutesSinceMidnight
        self.panelAlignment = panelAlignment
        self.compactWidth = compactWidth
        self.showsAdjustmentPanel = showsAdjustmentPanel
        self.accessibilityLabel = accessibilityLabel
        self.minuteStep = [1, 5, 10, 15, 20, 30].contains(minuteStep) ? minuteStep : 1
    }

    init(date: Binding<Date>, calendar: Calendar = .autoupdatingCurrent,
         compactWidth: CGFloat = 96, minuteStep: Int = 1, showsAdjustmentPanel: Bool = true,
         panelAlignment: Alignment = .center, accessibilityLabel: String) {
        self.init(minutesSinceMidnight: Binding(
            get: { calendar.component(.hour, from: date.wrappedValue) * 60 + calendar.component(.minute, from: date.wrappedValue) },
            set: { minutes in
                let normalized = HoverWheelRules.normalizedMinutesSinceMidnight(minutes)
                if let value = calendar.date(bySettingHour: normalized / 60, minute: normalized % 60,
                    second: calendar.component(.second, from: date.wrappedValue), of: date.wrappedValue) {
                    date.wrappedValue = value
                }
            }
        ), compactWidth: compactWidth, minuteStep: minuteStep, showsAdjustmentPanel: showsAdjustmentPanel,
           panelAlignment: panelAlignment, accessibilityLabel: accessibilityLabel)
    }

    var body: some View {
        HoverWheelField(
            title: formattedTime, compactWidth: compactWidth, panelWidth: 108, panelAlignment: panelAlignment, showsAdjustmentPanel: showsAdjustmentPanel,
            accessibilityLabel: accessibilityLabel, exactValue: { formattedTime }, exactHint: minuteStep == 1 ? "HH:mm (24-hour time)" : "HH:mm · \(minuteStep)-minute increments",
            onExactSubmit: { text in
                guard let value = HoverWheelRules.exactTimeMinutes(text), value % minuteStep == 0 else { return false }
                minutesSinceMidnight = value
                return true
            },
            onStep: { minutesSinceMidnight = HoverWheelRules.normalizedMinutesSinceMidnight(normalizedMinutes + $0 * minuteStep) }
        ) { edit, dismiss, interacting in
            HStack(spacing: 2) {
                ContinuousIntegerWheelColumn(value: hourBinding, range: 0...23, wraps: true, width: 34,
                    accessibilityLabel: "\(accessibilityLabel) hours", title: { String(format: "%02d", $0) }, onPreciseEdit: edit, onDismiss: dismiss, onInteractionChange: interacting)
                Text(":").font(.system(size: 11, weight: .semibold)).frame(width: 8)
                ContinuousIntegerWheelColumn(value: minuteBinding, range: 0...(60 / minuteStep - 1), wraps: true, width: 34,
                    accessibilityLabel: "\(accessibilityLabel) minutes", title: { String(format: "%02d", $0 * minuteStep) }, onPreciseEdit: edit, onDismiss: dismiss, onInteractionChange: interacting)
            }
        }
    }

    private var normalizedMinutes: Int { HoverWheelRules.normalizedMinutesSinceMidnight(minutesSinceMidnight) }
    private var formattedTime: String { String(format: "%02d:%02d", normalizedMinutes / 60, normalizedMinutes % 60) }
    private var hourBinding: Binding<Int> {
        Binding(get: { normalizedMinutes / 60 }, set: { minutesSinceMidnight = $0 * 60 + normalizedMinutes % 60 })
    }
    private var minuteBinding: Binding<Int> {
        Binding(get: { normalizedMinutes % 60 / minuteStep }, set: { minutesSinceMidnight = normalizedMinutes / 60 * 60 + $0 * minuteStep })
    }
}

struct CompactHoverDateWheel: View {
    @Binding private var date: Date
    private let calendar: Calendar
    private let yearRange: ClosedRange<Int>
    private let minimumDate: Date?
    private let compactWidth: CGFloat
    private let accessibilityLabel: String
    private let compactTitle: String?
    private let panelAlignment: Alignment

    init(date: Binding<Date>, calendar: Calendar = .autoupdatingCurrent, minimumDate: Date? = nil,
         compactWidth: CGFloat = 132, accessibilityLabel: String, compactTitle: String? = nil, panelAlignment: Alignment = .trailing) {
        self._date = date
        self.calendar = calendar
        self.minimumDate = minimumDate.map { calendar.startOfDay(for: $0) }
        let currentYear = calendar.component(.year, from: Date())
        let selectedYear = calendar.component(.year, from: date.wrappedValue)
        self.yearRange = min(currentYear, selectedYear)...max(currentYear + 20, selectedYear)
        self.compactWidth = compactWidth
        self.accessibilityLabel = accessibilityLabel
        self.compactTitle = compactTitle
        self.panelAlignment = panelAlignment
    }

    var body: some View {
        HoverWheelField(
            title: compactTitle ?? date.formatted(date: .numeric, time: .omitted), compactWidth: compactWidth,
            panelWidth: panelWidth, panelAlignment: panelAlignment, accessibilityLabel: accessibilityLabel,
            exactValue: { HoverWheelRules.exactDateTitle(date, calendar: calendar) }, exactHint: "YYYY-MM-DD",
            onExactSubmit: { text in
                guard let value = HoverWheelRules.exactDate(text, preserving: date, calendar: calendar),
                      minimumDate.map({ value >= $0 }) ?? true else { return false }
                date = value
                return true
            },
            onStep: { delta in
                if let next = calendar.date(byAdding: .day, value: delta, to: date) { updateDate(next) }
            }
        ) { edit, dismiss, interacting in
            HStack(spacing: 4) {
                ContinuousIntegerWheelColumn(value: monthBinding, range: 1...12, wraps: false, width: monthWidth,
                    accessibilityLabel: "\(accessibilityLabel) month", title: { calendar.shortMonthSymbols[$0 - 1] }, onPreciseEdit: edit, onDismiss: dismiss, onInteractionChange: interacting)
                ContinuousIntegerWheelColumn(value: dayBinding, range: dayRange, wraps: false, width: 34,
                    accessibilityLabel: "\(accessibilityLabel) day", title: { "\($0)" }, onPreciseEdit: edit, onDismiss: dismiss, onInteractionChange: interacting)
                ContinuousIntegerWheelColumn(value: yearBinding, range: yearRange, wraps: false, width: 49,
                    accessibilityLabel: "\(accessibilityLabel) year", title: { "\($0)" }, onPreciseEdit: edit, onDismiss: dismiss, onInteractionChange: interacting)
            }
        }
    }

    private var monthWidth: CGFloat {
        let font = NSFont.systemFont(ofSize: 15, weight: .semibold)
        return max(45, ceil(calendar.shortMonthSymbols.map { ($0 as NSString).size(withAttributes: [.font: font]).width }.max() ?? 0) + 4)
    }
    private var panelWidth: CGFloat { 184 + max(0, monthWidth - 45) }
    private var components: DateComponents { calendar.dateComponents([.year, .month, .day], from: date) }
    private var dayRange: ClosedRange<Int> { 1...(calendar.range(of: .day, in: .month, for: date)?.count ?? 28) }
    private func updateDate(_ value: Date) { date = minimumDate.map { max(value, $0) } ?? value }
    private var monthBinding: Binding<Int> {
        Binding(get: { components.month ?? 1 }, set: { updateDate(HoverWheelRules.replacingDateComponents(in: date, month: $0, calendar: calendar)) })
    }
    private var dayBinding: Binding<Int> {
        Binding(get: { components.day ?? 1 }, set: { updateDate(HoverWheelRules.replacingDateComponents(in: date, day: $0, calendar: calendar)) })
    }
    private var yearBinding: Binding<Int> {
        Binding(get: { components.year ?? yearRange.lowerBound }, set: { updateDate(HoverWheelRules.replacingDateComponents(in: date, year: $0, calendar: calendar)) })
    }
}

struct CompactHoverDurationWheel: View {
    @Binding private var totalMinutes: Int
    enum LabelStyle { case leadTime, duration }
    private let minimumMinutes: Int
    private let maximumMinutes: Int
    private let compactWidth: CGFloat
    private let accessibilityLabel: String
    private let panelAlignment: Alignment
    private let labelStyle: LabelStyle

    init(totalMinutes: Binding<Int>, minimumMinutes: Int = 0, maximumMinutes: Int = 10_080,
         compactWidth: CGFloat = 164, labelStyle: LabelStyle = .leadTime,
         accessibilityLabel: String, panelAlignment: Alignment = .center) {
        self._totalMinutes = totalMinutes
        self.minimumMinutes = max(minimumMinutes, 0)
        self.maximumMinutes = max(maximumMinutes, max(minimumMinutes, 0))
        self.compactWidth = compactWidth
        self.labelStyle = labelStyle
        self.accessibilityLabel = accessibilityLabel
        self.panelAlignment = panelAlignment
    }

    var body: some View {
        HoverWheelField(
            title: compactTitle, compactWidth: compactWidth, panelWidth: 144,
            panelAlignment: panelAlignment, accessibilityLabel: accessibilityLabel,
            exactValue: { "\(boundedMinutes)" }, exactHint: "Whole minutes: \(minimumMinutes)–\(maximumMinutes)",
            onExactSubmit: { text in
                guard let value = Int(text.trimmingCharacters(in: .whitespacesAndNewlines)),
                      (minimumMinutes...maximumMinutes).contains(value) else { return false }
                totalMinutes = value
                return true
            },
            onStep: { totalMinutes = min(max(boundedMinutes + $0, minimumMinutes), maximumMinutes) }
        ) { edit, dismiss, interacting in
            HStack(spacing: 2) {
                ContinuousIntegerWheelColumn(value: hoursBinding, range: (minimumMinutes / 60)...(maximumMinutes / 60),
                    wraps: false, width: 34, accessibilityLabel: "\(accessibilityLabel) hours", title: { "\($0)" }, onPreciseEdit: edit, onDismiss: dismiss, onInteractionChange: interacting)
                Text("hr").font(.system(size: 11, weight: .semibold)).frame(width: 16)
                ContinuousIntegerWheelColumn(value: minutesBinding, range: minuteRange, wraps: false, width: 34,
                    accessibilityLabel: "\(accessibilityLabel) minutes", title: { String(format: "%02d", $0) }, onPreciseEdit: edit, onDismiss: dismiss, onInteractionChange: interacting)
                Text("min").font(.system(size: 11, weight: .semibold)).frame(width: 22)
            }
        }
    }

    private var boundedMinutes: Int { min(max(totalMinutes, minimumMinutes), maximumMinutes) }
    private var hours: Int { boundedMinutes / 60 }
    private var minutes: Int { boundedMinutes % 60 }
    private var compactTitle: String {
        switch labelStyle {
        case .leadTime: return HoverWheelRules.leadTimeTitle(minutes: boundedMinutes)
        case .duration: return HoverWheelRules.durationTitle(minutes: boundedMinutes)
        }
    }
    private var minuteRange: ClosedRange<Int> {
        let lower = hours == minimumMinutes / 60 ? minimumMinutes % 60 : 0
        let upper = hours == maximumMinutes / 60 ? maximumMinutes % 60 : 59
        return lower...max(lower, upper)
    }
    private var hoursBinding: Binding<Int> {
        Binding(get: { hours }, set: { totalMinutes = min(max($0 * 60 + minutes, minimumMinutes), maximumMinutes) })
    }
    private var minutesBinding: Binding<Int> {
        Binding(get: { minutes }, set: { totalMinutes = min(max(hours * 60 + $0, minimumMinutes), maximumMinutes) })
    }
}

private struct ContinuousIntegerWheelColumn: View {
    @Binding var value: Int
    let range: ClosedRange<Int>
    let wraps: Bool
    let width: CGFloat
    let accessibilityLabel: String
    let title: (Int) -> String
    let onPreciseEdit: () -> Void
    let onDismiss: () -> Void
    let onInteractionChange: (Bool) -> Void
    @State private var wheelOffset: CGFloat = 0
    @State private var dragStart: Int?
    @State private var dragPosition: HoverWheelPosition?

    var body: some View {
        ZStack {
            VStack(spacing: 0) {
                ForEach(HoverWheelRules.visibleRowOffsets, id: \.self) { rowOffset in
                    Text(titleForRow(rowOffset))
                        .font(.system(size: 15, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .foregroundColor(.textPrimary)
                        .opacity(opacity(for: rowOffset))
                        .frame(maxWidth: .infinity)
                        .frame(height: HoverWheelRules.rowHeight)
                }
            }
            .offset(y: dragPosition?.offset ?? wheelOffset)
            .frame(height: HoverWheelRules.contentHeight)
            .clipped()
            .mask(LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.12),
                .init(color: .black, location: 0.88), .init(color: .clear, location: 1)], startPoint: .top, endPoint: .bottom))

            ContinuousScrollWheelCaptureView(
                onScroll: scrollContinuously, onScrollEnded: finishContinuousScroll,
                onClick: onPreciseEdit, onStep: step, onCancel: onDismiss,
                onDrag: previewDrag, onDragEnded: finishDrag, onDragCancelled: cancelDrag
            )
            .accessibilityHidden(true)
        }
        .frame(width: width, height: HoverWheelRules.contentHeight)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityLabel)
        .accessibilityValue(title(value))
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: step(1)
            case .decrement: step(-1)
            @unknown default: break
            }
        }
        .accessibilityAction(named: Text("Edit exact value"), onPreciseEdit)
        .onDisappear { cancelDrag(); wheelOffset = 0 }
    }

    private var count: Int { range.upperBound - range.lowerBound + 1 }
    private var selectedIndex: Int { min(max(value - range.lowerBound, 0), count - 1) }
    private func titleForRow(_ offset: Int) -> String {
        let raw = (dragPosition?.index ?? selectedIndex) + offset
        guard wraps || (0..<count).contains(raw) else { return "" }
        return title(range.lowerBound + (wraps ? HoverWheelRules.wrappedIndex(raw, count: count) : raw))
    }
    private func opacity(for offset: Int) -> Double {
        let distance = abs(CGFloat(offset) + (dragPosition?.offset ?? wheelOffset) / HoverWheelRules.rowHeight)
        return max(0.16, 1 - Double(distance) * 0.48)
    }
    private func step(_ delta: Int) {
        let index = wraps ? HoverWheelRules.wrappedIndex(selectedIndex + delta, count: count) : min(max(selectedIndex + delta, 0), count - 1)
        value = range.lowerBound + index
        wheelOffset = 0
    }
    private func scrollContinuously(_ delta: CGFloat) {
        guard delta != 0, dragStart == nil else { return }
        let position = HoverWheelRules.continuousPosition(currentIndex: selectedIndex, currentOffset: wheelOffset,
            delta: delta, count: count, wraps: wraps)
        var transaction = Transaction()
        transaction.animation = nil
        withTransaction(transaction) { value = range.lowerBound + position.index; wheelOffset = position.offset }
    }
    private func finishContinuousScroll() {
        guard dragStart == nil else { return }
        let position = HoverWheelRules.snappedPosition(currentIndex: selectedIndex, currentOffset: wheelOffset, count: count, wraps: wraps)
        value = range.lowerBound + position.index
        wheelOffset = position.offset
        withAnimation(.interactiveSpring(response: 0.22, dampingFraction: 0.88)) { wheelOffset = 0 }
    }
    private func previewDrag(_ translation: CGFloat) {
        if dragStart == nil { dragStart = selectedIndex; wheelOffset = 0; onInteractionChange(true) }
        let position = HoverWheelRules.continuousPosition(currentIndex: dragStart ?? selectedIndex, currentOffset: 0,
            delta: translation, count: count, wraps: wraps)
        var transaction = Transaction()
        transaction.animation = nil
        withTransaction(transaction) { dragPosition = position }
    }
    private func finishDrag() {
        guard let position = dragPosition else { return }
        let snapped = HoverWheelRules.snappedPosition(currentIndex: position.index, currentOffset: position.offset, count: count, wraps: wraps)
        value = range.lowerBound + snapped.index
        dragStart = nil
        dragPosition = nil
        onInteractionChange(false)
        wheelOffset = snapped.offset
        withAnimation(.interactiveSpring(response: 0.22, dampingFraction: 0.88)) { wheelOffset = 0 }
    }
    private func cancelDrag() {
        let wasDragging = dragStart != nil
        dragStart = nil
        dragPosition = nil
        if wasDragging { onInteractionChange(false) }
    }
}

private struct ContinuousScrollWheelCaptureView: NSViewRepresentable {
    let onScroll: (CGFloat) -> Void
    let onScrollEnded: () -> Void
    var onClick: () -> Void = {}
    var onStep: (Int) -> Void = { _ in }
    var onCancel: () -> Void = {}
    var onDrag: ((CGFloat) -> Void)?
    var onDragEnded: () -> Void = {}
    var onDragCancelled: () -> Void = {}

    func makeNSView(context: Context) -> ContinuousScrollWheelCaptureNSView {
        let view = ContinuousScrollWheelCaptureNSView()
        updateNSView(view, context: context)
        return view
    }
    func updateNSView(_ view: ContinuousScrollWheelCaptureNSView, context: Context) {
        view.onScroll = onScroll
        view.onScrollEnded = onScrollEnded
        view.onClick = onClick
        view.onStep = onStep
        view.onCancel = onCancel
        view.onDrag = onDrag
        view.onDragEnded = onDragEnded
        view.onDragCancelled = onDragCancelled
    }
    static func dismantleNSView(_ view: ContinuousScrollWheelCaptureNSView, coordinator: ()) { view.cancelInteraction() }
}

private final class ContinuousScrollWheelCaptureNSView: NSView {
    var onScroll: ((CGFloat) -> Void)?
    var onScrollEnded: (() -> Void)?
    var onClick: (() -> Void)?
    var onStep: ((Int) -> Void)?
    var onCancel: (() -> Void)?
    var onDrag: ((CGFloat) -> Void)?
    var onDragEnded: (() -> Void)?
    var onDragCancelled: (() -> Void)?
    private var scrollEndWorkItem: DispatchWorkItem?
    private var dragOrigin: NSPoint?
    private var isDragging = false

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        dragOrigin = event.locationInWindow
        isDragging = false
    }
    override func mouseDragged(with event: NSEvent) {
        guard let origin = dragOrigin, onDrag != nil else { return }
        let delta = origin.y - event.locationInWindow.y
        guard isDragging || abs(delta) >= 3 else { return }
        isDragging = true
        onDrag?(delta)
    }
    override func mouseUp(with event: NSEvent) {
        guard dragOrigin != nil else { return }
        let didDrag = isDragging
        dragOrigin = nil
        isDragging = false
        if didDrag { onDragEnded?() } else { onClick?() }
    }
    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 126: onStep?(1)
        case 125: onStep?(-1)
        case 36, 76, 49: onClick?()
        case 53: cancelInteraction(); onCancel?(); window?.makeFirstResponder(nil)
        default: super.keyDown(with: event)
        }
    }
    override func resignFirstResponder() -> Bool { cancelInteraction(); return super.resignFirstResponder() }
    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil { cancelInteraction() }
        super.viewWillMove(toWindow: newWindow)
    }
    override func scrollWheel(with event: NSEvent) {
        let delta = event.scrollingDeltaY * (event.hasPreciseScrollingDeltas ? 1 : 10)
        guard delta != 0 else { return }
        onScroll?(delta)
        scrollEndWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.onScrollEnded?() }
        scrollEndWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.11, execute: work)
    }
    func cancelInteraction() {
        scrollEndWorkItem?.cancel()
        if isDragging { onDragCancelled?() }
        dragOrigin = nil
        isDragging = false
    }
    deinit { scrollEndWorkItem?.cancel() }
}
