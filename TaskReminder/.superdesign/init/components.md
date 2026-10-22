# Shared SwiftUI components

## Popup/Badge.swift
```swift
import SwiftUI

struct Badge: View {
    let text: String
    var color: Color = .secondary
    
    var body: some View {
        Text(text)
            .font(.system(size: 10, weight: .medium))
            .padding(.horizontal, 8)
            .padding(.vertical, 2)
            .background(color.opacity(0.15))
            .foregroundColor(color)
            .cornerRadius(6)
    }
}

```

## Popup/ProgressNotesHistoryView.swift
```swift
import SwiftUI

struct ProgressNotesHistoryView: View {
    let notes: [ProgressSegment]
    var maximumCount = 3
    var showEmptyState = true
    var compact = false

    private var visibleNotes: [ProgressSegment] {
        Array(notes.sorted { $0.timestamp < $1.timestamp }.suffix(maximumCount).reversed())
    }

    var body: some View {
        if visibleNotes.isEmpty && !showEmptyState {
            EmptyView()
        } else {
            VStack(alignment: .leading, spacing: compact ? 3 : Spacing.xs) {
                Label("Progress Notes", systemImage: "note.text")
                    .font(.system(size: compact ? 10 : 12, weight: .semibold))
                    .foregroundColor(.textSecondary)

                if visibleNotes.isEmpty {
                    Text("No progress notes yet")
                        .font(.system(size: 11))
                        .foregroundColor(.textSecondary)
                } else {
                    ForEach(visibleNotes) { note in
                        HStack(alignment: .firstTextBaseline, spacing: Spacing.xs) {
                            Text("\(Int(note.progress * 100))%")
                                .font(.system(size: 10, weight: .bold, design: .monospaced))
                                .foregroundColor(.primaryGreen)
                                .frame(width: 34, alignment: .leading)
                            Text(note.note)
                                .font(.system(size: compact ? 10 : 11))
                                .foregroundColor(.textPrimary)
                                .lineLimit(compact ? 1 : 3)
                            Spacer(minLength: 4)
                            Text(note.timestamp.formatted(date: compact ? .omitted : .abbreviated, time: .shortened))
                                .font(.system(size: 9))
                                .foregroundColor(.textSecondary)
                                .lineLimit(1)
                        }
                    }
                }
            }
        }
    }
}

```

## Popup/DueDateEditor.swift
```swift
import SwiftUI

enum DueDateEditorRules {
    static let defaultDueDateOffsetDays = 3
    static let quickPickerDayCount = 56
    static let defaultReminderHour = 18
    static let defaultMinutesPrior = 10
    static func isFutureReminder(_ dueDate: Date, now: Date) -> Bool {
        dueDate > now
    }

    static func reminderAlertDate(
        dueDate: Date,
        minutesPrior: Int,
        calendar: Calendar
    ) -> Date {
        calendar.date(
            byAdding: .minute,
            value: -min(max(minutesPrior, 0), 10_080),
            to: dueDate
        ) ?? dueDate
    }

    static func defaultDueDate(
        referenceDate: Date,
        calendar: Calendar
    ) -> Date {
        calendar.date(
            byAdding: .day,
            value: defaultDueDateOffsetDays,
            to: calendar.startOfDay(for: referenceDate)
        ) ?? calendar.startOfDay(for: referenceDate)
    }

    static func quickPickerDates(
        referenceDate: Date,
        calendar: Calendar
    ) -> [Date] {
        let start = calendar.startOfDay(for: referenceDate)
        return (0..<quickPickerDayCount).compactMap {
            calendar.date(byAdding: .day, value: $0, to: start)
        }
    }

    static func monthStart(
        containing date: Date,
        calendar: Calendar
    ) -> Date {
        calendar.dateInterval(of: .month, for: date)?.start
            ?? calendar.startOfDay(for: date)
    }

    static func monthGridDates(
        containing date: Date,
        calendar: Calendar
    ) -> [Date] {
        let monthStart = monthStart(containing: date, calendar: calendar)
        let weekday = calendar.component(.weekday, from: monthStart)
        let leadingDays = (weekday - calendar.firstWeekday + 7) % 7
        let gridStart = calendar.date(
            byAdding: .day,
            value: -leadingDays,
            to: monthStart
        ) ?? monthStart
        return (0..<42).compactMap {
            calendar.date(byAdding: .day, value: $0, to: gridStart)
        }
    }

    static func orderedWeekdaySymbols(calendar: Calendar) -> [String] {
        let symbols = calendar.veryShortStandaloneWeekdaySymbols
        let startIndex = max(min(calendar.firstWeekday - 1, symbols.count - 1), 0)
        return Array(symbols[startIndex...] + symbols[..<startIndex])
    }

    static func selectingDate(
        _ date: Date,
        existingDueDate: Date?,
        hasSpecificTime: Bool,
        calendar: Calendar
    ) -> Date {
        let selectedDay = calendar.startOfDay(for: date)
        guard hasSpecificTime else { return selectedDay }
        let time = existingDueDate.map {
            calendar.dateComponents([.hour, .minute], from: $0)
        } ?? DateComponents(hour: defaultReminderHour, minute: 0)
        return calendar.date(
            bySettingHour: time.hour ?? defaultReminderHour,
            minute: time.minute ?? 0,
            second: 0,
            of: selectedDay
        ) ?? selectedDay
    }

    static func settingTime(
        _ time: Date,
        on dueDate: Date?,
        referenceDate: Date,
        calendar: Calendar
    ) -> Date {
        let day = calendar.startOfDay(for: dueDate ?? referenceDate)
        let components = calendar.dateComponents([.hour, .minute], from: time)
        return calendar.date(
            bySettingHour: components.hour ?? defaultReminderHour,
            minute: components.minute ?? 0,
            second: 0,
            of: day
        ) ?? day
    }
}

struct DueDateEditor: View {
    @Binding private var dueDate: Date?
    @Binding private var dueDateHasTime: Bool
    @Binding private var reminderMinutesPrior: Int?

    private let showsReminderOptions: Bool
    private let calendar: Calendar

    @State private var showsCalendar = false
    @State private var referenceDate: Date
    @State private var displayedMonth: Date

    init(
        dueDate: Binding<Date?>,
        dueDateHasTime: Binding<Bool> = .constant(false),
        reminderMinutesPrior: Binding<Int?> = .constant(nil),
        showsReminderOptions: Bool = false,
        calendar: Calendar = .autoupdatingCurrent,
        now: Date = Date()
    ) {
        self._dueDate = dueDate
        self._dueDateHasTime = dueDateHasTime
        self._reminderMinutesPrior = reminderMinutesPrior
        self.showsReminderOptions = showsReminderOptions
        self.calendar = calendar
        let referenceDate = calendar.startOfDay(for: now)
        let initialDueDate = dueDate.wrappedValue ?? DueDateEditorRules.defaultDueDate(
            referenceDate: referenceDate,
            calendar: calendar
        )
        self._referenceDate = State(initialValue: referenceDate)
        self._displayedMonth = State(
            initialValue: DueDateEditorRules.monthStart(
                containing: initialDueDate,
                calendar: calendar
            )
        )
    }

    private var timeBinding: Binding<Date> {
        Binding(
            get: {
                dueDate ?? calendar.date(
                    bySettingHour: DueDateEditorRules.defaultReminderHour,
                    minute: 0,
                    second: 0,
                    of: referenceDate
                ) ?? referenceDate
            },
            set: { time in
                dueDate = DueDateEditorRules.settingTime(
                    time,
                    on: dueDate,
                    referenceDate: referenceDate,
                    calendar: calendar
                )
                dueDateHasTime = true
                if reminderMinutesPrior == nil {
                    reminderMinutesPrior = DueDateEditorRules.defaultMinutesPrior
                }
            }
        )
    }

    private var minutesPriorBinding: Binding<Int> {
        Binding(
            get: { reminderMinutesPrior ?? DueDateEditorRules.defaultMinutesPrior },
            set: { reminderMinutesPrior = min(max($0, 0), 10_080) }
        )
    }

    private var reminderTimeMinutesBinding: Binding<Int> {
        Binding(
            get: {
                let components = calendar.dateComponents(
                    [.hour, .minute],
                    from: timeBinding.wrappedValue
                )
                return (components.hour ?? DueDateEditorRules.defaultReminderHour) * 60
                    + (components.minute ?? 0)
            },
            set: { minutes in
                let normalized = HoverWheelRules.normalizedMinutesSinceMidnight(minutes)
                let time = calendar.date(
                    from: DateComponents(
                        hour: normalized / 60,
                        minute: normalized % 60
                    )
                ) ?? referenceDate
                timeBinding.wrappedValue = time
            }
        )
    }

    private var quickPickerDates: [Date] {
        DueDateEditorRules.quickPickerDates(
            referenceDate: referenceDate,
            calendar: calendar
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.sm) {
            HStack(spacing: Spacing.sm) {
                Text(showsReminderOptions ? "Reminder Date" : "Due Date")
                    .font(.system(size: 13, weight: .semibold))
                Spacer()
                Text(dueDateLabel)
                    .captionStyle()
            }

            HStack(spacing: 8) {
                ScrollViewReader { proxy in
                    ScrollView(.horizontal, showsIndicators: false) {
                        LazyHStack(spacing: 5) {
                            ForEach(quickPickerDates, id: \.self) { date in
                                dateButton(date)
                                    .id(calendar.startOfDay(for: date))
                            }
                        }
                        .padding(.vertical, 1)
                    }
                    .frame(height: 50)
                    .onAppear {
                        ensureDefaultDueDate()
                        scrollToSelection(using: proxy)
                    }
                    .onChange(of: dueDate) { _ in
                        scrollToSelection(using: proxy)
                    }
                }

                Button {
                    if !showsCalendar {
                        syncDisplayedMonthToSelection()
                    }
                    showsCalendar.toggle()
                } label: {
                    Image(systemName: "calendar")
                        .font(.system(size: 15, weight: .semibold))
                        .frame(width: 32, height: 48)
                }
                .buttonStyle(.plain)
                .foregroundColor(.primaryBlue)
                .accessibilityLabel("Open full calendar")
                .popover(isPresented: $showsCalendar, arrowEdge: .bottom) {
                    fullCalendar
                }
            }

            if showsReminderOptions {
                Divider()
                reminderControls
            }
        }
        .onAppear {
            ensureReminderDefaults()
        }
    }

    private func dateButton(_ date: Date) -> some View {
        let isSelected = dueDate.map { calendar.isDate($0, inSameDayAs: date) } ?? false
        return Button {
            selectDate(date)
        } label: {
            VStack(spacing: 3) {
                Text(date.formatted(.dateTime.weekday(.narrow)))
                    .font(.system(size: 10, weight: .semibold))
                Text(date.formatted(.dateTime.day()))
                    .font(.system(size: 15, weight: .bold, design: .rounded))
            }
            .foregroundColor(isSelected ? .white : .textPrimary)
            .frame(width: 38, height: 46)
            .background(isSelected ? Color.primaryBlue : Color.cardBackground)
            .cornerRadius(8)
            .overlay(
                RoundedRectangle(cornerRadius: 8)
                    .stroke(isSelected ? Color.primaryBlue : Color.borderColor, lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
        .accessibilityLabel(date.formatted(.dateTime.weekday(.wide).month(.wide).day()))
        .accessibilityValue(isSelected ? "Selected" : "Not selected")
    }

    private var reminderControls: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: Spacing.md) {
                Label("Time", systemImage: "clock")
                    .font(.system(size: 13, weight: .medium))
                Spacer()
                CompactHoverTimeWheel(
                    minutesSinceMidnight: reminderTimeMinutesBinding,
                    accessibilityLabel: "Reminder time"
                )
            }

            HStack(spacing: Spacing.md) {
                Label("Alert", systemImage: "bell")
                    .font(.system(size: 13, weight: .medium))
                Spacer()
                CompactHoverDurationWheel(
                    totalMinutes: minutesPriorBinding,
                    maximumMinutes: 10_080,
                    compactWidth: 164,
                    accessibilityLabel: "Alert timing"
                )
            }

            Label(reminderSummary, systemImage: "bell.fill")
                .font(.system(size: 11, weight: .medium))
                .foregroundColor(.textSecondary)
                .padding(.top, 2)
        }
    }

    private var fullCalendar: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .firstTextBaseline) {
                Text("Choose any due date")
                    .font(.system(size: 18, weight: .bold))
                Spacer()
                Text(dueDateLabel)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(.textSecondary)
            }

            HStack {
                Text(displayedMonth.formatted(.dateTime.month(.wide).year()))
                    .font(.system(size: 16, weight: .semibold))
                Spacer()
                HStack(spacing: 4) {
                    calendarNavigationButton(
                        systemName: "chevron.left",
                        accessibilityLabel: "Previous month",
                        monthDelta: -1
                    )
                    Button {
                        displayedMonth = DueDateEditorRules.monthStart(
                            containing: referenceDate,
                            calendar: calendar
                        )
                    } label: {
                        Text("Today")
                            .font(.system(size: 11, weight: .semibold))
                            .frame(height: 28)
                            .padding(.horizontal, 6)
                    }
                    .buttonStyle(.plain)
                    .foregroundColor(.primaryBlue)
                    .accessibilityLabel("Show current month")
                    calendarNavigationButton(
                        systemName: "chevron.right",
                        accessibilityLabel: "Next month",
                        monthDelta: 1
                    )
                }
            }

            calendarGrid

            Divider()

            HStack(spacing: Spacing.md) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Selected")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundColor(.textSecondary)
                    Text(selectedDateDescription)
                        .font(.system(size: 13, weight: .semibold))
                }
                Spacer()
                Button("Done") { showsCalendar = false }
                    .buttonStyle(PrimaryButtonStyle(color: .primaryBlue))
            }
        }
        .padding(18)
        .frame(width: 380)
        .background(Color.cardBackground)
    }

    private var calendarGrid: some View {
        let columns = Array(
            repeating: GridItem(.flexible(minimum: 32), spacing: 6),
            count: 7
        )
        return VStack(spacing: 8) {
            LazyVGrid(columns: columns, spacing: 6) {
                ForEach(
                    Array(
                        DueDateEditorRules.orderedWeekdaySymbols(
                            calendar: calendar
                        ).enumerated()
                    ),
                    id: \.offset
                ) { _, symbol in
                    Text(symbol.uppercased())
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundColor(.textSecondary)
                        .frame(maxWidth: .infinity)
                }
            }

            LazyVGrid(columns: columns, spacing: 6) {
                ForEach(
                    DueDateEditorRules.monthGridDates(
                        containing: displayedMonth,
                        calendar: calendar
                    ),
                    id: \.self
                ) { date in
                    calendarDayButton(date)
                }
            }
        }
    }

    private func calendarDayButton(_ date: Date) -> some View {
        let isSelected = dueDate.map { calendar.isDate($0, inSameDayAs: date) } ?? false
        let isToday = calendar.isDateInToday(date)
        let isDisplayedMonth = calendar.isDate(
            date,
            equalTo: displayedMonth,
            toGranularity: .month
        )
        return Button {
            selectDate(date)
            displayedMonth = DueDateEditorRules.monthStart(
                containing: date,
                calendar: calendar
            )
        } label: {
            Text(date.formatted(.dateTime.day()))
                .font(.system(size: 13, weight: isSelected ? .bold : .medium, design: .rounded))
                .foregroundColor(
                    isSelected
                        ? .white
                        : isDisplayedMonth ? .textPrimary : .textSecondary.opacity(0.55)
                )
                .frame(maxWidth: .infinity, minHeight: 34)
                .background(
                    RoundedRectangle(cornerRadius: 8)
                        .fill(
                            isSelected
                                ? Color.primaryBlue
                                : isToday ? Color.primaryBlue.opacity(0.12) : Color.clear
                        )
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 8)
                        .stroke(
                            isToday && !isSelected ? Color.primaryBlue.opacity(0.7) : Color.clear,
                            lineWidth: 1
                        )
                )
        }
        .buttonStyle(.plain)
        .accessibilityLabel(date.formatted(.dateTime.weekday(.wide).month(.wide).day().year()))
        .accessibilityValue(isSelected ? "Selected" : "Not selected")
    }

    private func calendarNavigationButton(
        systemName: String,
        accessibilityLabel: String,
        monthDelta: Int
    ) -> some View {
        Button {
            displayedMonth = calendar.date(
                byAdding: .month,
                value: monthDelta,
                to: displayedMonth
            ) ?? displayedMonth
        } label: {
            Image(systemName: systemName)
                .font(.system(size: 11, weight: .bold))
                .frame(width: 28, height: 28)
                .background(Color.textSecondary.opacity(0.12))
                .cornerRadius(7)
        }
        .buttonStyle(.plain)
        .foregroundColor(.textPrimary)
        .accessibilityLabel(accessibilityLabel)
    }

    private func selectDate(_ date: Date) {
        dueDate = DueDateEditorRules.selectingDate(
            date,
            existingDueDate: dueDate,
            hasSpecificTime: dueDateHasTime,
            calendar: calendar
        )
    }

    private func ensureDefaultDueDate() {
        guard dueDate == nil else { return }
        dueDate = DueDateEditorRules.defaultDueDate(
            referenceDate: referenceDate,
            calendar: calendar
        )
    }

    private func ensureReminderDefaults() {
        guard showsReminderOptions else { return }

        let selectedDate = dueDate ?? DueDateEditorRules.defaultDueDate(
            referenceDate: referenceDate,
            calendar: calendar
        )
        if !dueDateHasTime {
            let defaultTime = calendar.date(
                bySettingHour: DueDateEditorRules.defaultReminderHour,
                minute: 0,
                second: 0,
                of: selectedDate
            ) ?? selectedDate
            dueDate = DueDateEditorRules.settingTime(
                defaultTime,
                on: selectedDate,
                referenceDate: referenceDate,
                calendar: calendar
            )
        }
        dueDateHasTime = true
        let minutes = min(max(
            reminderMinutesPrior ?? DueDateEditorRules.defaultMinutesPrior,
            0
        ), 10_080)
        reminderMinutesPrior = minutes
    }

    private func syncDisplayedMonthToSelection() {
        let selectedDate = dueDate ?? DueDateEditorRules.defaultDueDate(
            referenceDate: referenceDate,
            calendar: calendar
        )
        displayedMonth = DueDateEditorRules.monthStart(
            containing: selectedDate,
            calendar: calendar
        )
    }

    private func scrollToSelection(using proxy: ScrollViewProxy) {
        guard let dueDate else { return }
        let selectedDay = calendar.startOfDay(for: dueDate)
        guard quickPickerDates.contains(where: {
            calendar.isDate($0, inSameDayAs: selectedDay)
        }) else { return }
        DispatchQueue.main.async {
            proxy.scrollTo(selectedDay, anchor: .center)
        }
    }

    private var dueDateLabel: String {
        guard let dueDate else { return "In 3 days" }
        if calendar.isDateInToday(dueDate) {
            return dueDateHasTime
                ? "Today · \(dueDate.formatted(date: .omitted, time: .shortened))"
                : "Today"
        }
        return dueDate.formatted(
            date: .abbreviated,
            time: dueDateHasTime ? .shortened : .omitted
        )
    }

    private var selectedDateDescription: String {
        guard let dueDate else { return "In 3 days" }
        return dueDate.formatted(.dateTime.weekday(.wide).month(.wide).day().year())
    }

    private var reminderSummary: String {
        guard let dueDate, dueDateHasTime else { return "" }
        let minutes = reminderMinutesPrior ?? DueDateEditorRules.defaultMinutesPrior
        let alertDate = DueDateEditorRules.reminderAlertDate(
            dueDate: dueDate,
            minutesPrior: minutes,
            calendar: calendar
        )
        let dayDescription: String
        if calendar.isDateInToday(alertDate) {
            dayDescription = "today"
        } else if calendar.isDateInTomorrow(alertDate) {
            dayDescription = "tomorrow"
        } else {
            dayDescription = alertDate.formatted(date: .abbreviated, time: .omitted)
        }
        return "You’ll be reminded \(dayDescription) at \(alertDate.formatted(date: .omitted, time: .shortened))."
    }
}

```

## Extensions/StyleGuide.swift
```swift
import SwiftUI

// MARK: - Corner Radius

struct CornerRadius {
    static let window: CGFloat = 16
    static let card: CGFloat = 12
    static let button: CGFloat = 8
    static let badge: CGFloat = 6
    static let input: CGFloat = 6
}

// MARK: - Spacing

struct Spacing {
    static let xs: CGFloat = 4
    static let sm: CGFloat = 8
    static let md: CGFloat = 12
    static let lg: CGFloat = 16
    static let xl: CGFloat = 24
    static let xxl: CGFloat = 32
}

// MARK: - Typography Modifiers

extension View {
    func titleStyle() -> some View {
        self.font(.system(size: 20, weight: .bold))
            .foregroundColor(.textPrimary)
    }
    
    func subtitleStyle() -> some View {
        self.font(.system(size: 16, weight: .semibold))
            .foregroundColor(.textPrimary)
    }
    
    func bodyStyle() -> some View {
        self.font(.system(size: 14, weight: .regular))
            .foregroundColor(.textPrimary)
    }
    
    func captionStyle() -> some View {
        self.font(.system(size: 12, weight: .regular))
            .foregroundColor(.textSecondary)
    }
    
    func timerStyle() -> some View {
        self.font(.system(size: 18, weight: .regular, design: .monospaced))
            .foregroundColor(.textPrimary)
    }
}

// MARK: - Button Styles

struct PrimaryButtonStyle: ButtonStyle {
    var color: Color? = nil
    var fallback: Color = .primaryGreen
    @Environment(\.listTheme) private var theme
    
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 14, weight: .semibold))
            .foregroundColor(color == nil ? (theme?.accentText ?? .white) : .white)
            .padding(.horizontal, 20)
            .padding(.vertical, 10)
            .background((color ?? theme?.accent ?? fallback).opacity(configuration.isPressed ? 0.8 : 1.0))
            .cornerRadius(CornerRadius.button)
            .scaleEffect(configuration.isPressed ? 0.97 : 1.0)
            .animation(.easeOut(duration: 0.15), value: configuration.isPressed)
    }
}

struct SecondaryButtonStyle: ButtonStyle {
    @Environment(\.listTheme) private var theme

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 14, weight: .medium))
            .foregroundColor(theme?.accent ?? .primaryBlue)
            .padding(.horizontal, 20)
            .padding(.vertical, 10)
            .background((theme?.color ?? .primaryBlue).opacity(configuration.isPressed ? 0.2 : 0.1))
            .cornerRadius(CornerRadius.button)
            .scaleEffect(configuration.isPressed ? 0.97 : 1.0)
            .animation(.easeOut(duration: 0.15), value: configuration.isPressed)
    }
}

struct GhostButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 14, weight: .medium))
            .foregroundColor(.textSecondary)
            .padding(.horizontal, 20)
            .padding(.vertical, 10)
            .opacity(configuration.isPressed ? 0.5 : 1.0)
    }
}

struct DangerButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 14, weight: .semibold))
            .foregroundColor(.white)
            .padding(.horizontal, 20)
            .padding(.vertical, 10)
            .background(Color.primaryRed.opacity(configuration.isPressed ? 0.8 : 1.0))
            .cornerRadius(CornerRadius.button)
            .scaleEffect(configuration.isPressed ? 0.97 : 1.0)
            .animation(.easeOut(duration: 0.15), value: configuration.isPressed)
    }
}

// MARK: - Card Modifier

extension View {
    func cardStyle() -> some View {
        self
            .padding(Spacing.md)
            .listThemeSurface(.inner, radius: CornerRadius.card, borderWidth: 0.5)
    }
    
    func solidPanelStyle(cornerRadius: CGFloat = CornerRadius.window, borderWidth: CGFloat = 1.5) -> some View {
        self
            .listThemeSurface(.outer, radius: cornerRadius, borderWidth: borderWidth)
            .shadow(color: .black.opacity(0.22), radius: 24, x: 0, y: 12)
    }
}

// MARK: - VisualEffectView for Translucent Materials

struct VisualEffectView: NSViewRepresentable {
    let material: NSVisualEffectView.Material
    let blendingMode: NSVisualEffectView.BlendingMode
    
    init(material: NSVisualEffectView.Material = .popover, blendingMode: NSVisualEffectView.BlendingMode = .behindWindow) {
        self.material = material
        self.blendingMode = blendingMode
    }
    
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = material
        view.blendingMode = blendingMode
        view.state = .active
        return view
    }
    
    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {}
}

```