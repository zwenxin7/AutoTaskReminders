import SwiftUI

struct ReminderLeadTimePreset: Identifiable, Equatable {
    let minutes: Int
    let title: String

    var id: Int { minutes }
}

enum DueDateEditorRules {
    static let defaultDueDateOffsetDays = 3
    static let quickPickerDayCount = 56
    static let defaultReminderHour = 18
    static let defaultMinutesPrior = 10
    static let reminderLeadTimePresets = [
        ReminderLeadTimePreset(minutes: 0, title: "At time"),
        ReminderLeadTimePreset(minutes: 5, title: "5 minutes before"),
        ReminderLeadTimePreset(minutes: 10, title: "10 minutes before"),
        ReminderLeadTimePreset(minutes: 15, title: "15 minutes before"),
        ReminderLeadTimePreset(minutes: 30, title: "30 minutes before"),
        ReminderLeadTimePreset(minutes: 60, title: "1 hour before"),
        ReminderLeadTimePreset(minutes: 1_440, title: "1 day before")
    ]

    static func reminderLeadTimeLabel(minutes: Int) -> String {
        if let preset = reminderLeadTimePresets.first(where: { $0.minutes == minutes }) {
            return preset.title
        }
        return "\(minutes) minutes before"
    }

    static func isPresetReminderLeadTime(_ minutes: Int) -> Bool {
        reminderLeadTimePresets.contains { $0.minutes == minutes }
    }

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
    @State private var showsCustomLeadTime = false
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
                DatePicker(
                    "Reminder time",
                    selection: timeBinding,
                    displayedComponents: .hourAndMinute
                )
                .labelsHidden()
                .datePickerStyle(.field)
                .fixedSize()
            }

            HStack(spacing: Spacing.md) {
                Label("Alert", systemImage: "bell")
                    .font(.system(size: 13, weight: .medium))
                Spacer()
                leadTimeMenu
            }

            if showsCustomLeadTime {
                HStack(spacing: Spacing.sm) {
                    Spacer()
                    TextField("Minutes", value: minutesPriorBinding, format: .number)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 80)
                        .multilineTextAlignment(.trailing)
                    Text("minutes before")
                        .font(.system(size: 12))
                        .foregroundColor(.textSecondary)
                }
            }

            Label(reminderSummary, systemImage: "bell.fill")
                .font(.system(size: 11, weight: .medium))
                .foregroundColor(.textSecondary)
                .padding(.top, 2)
        }
    }

    private var leadTimeMenu: some View {
        Menu {
            ForEach(DueDateEditorRules.reminderLeadTimePresets) { preset in
                Button {
                    reminderMinutesPrior = preset.minutes
                    showsCustomLeadTime = false
                } label: {
                    if reminderMinutesPrior == preset.minutes {
                        Label(preset.title, systemImage: "checkmark")
                    } else {
                        Text(preset.title)
                    }
                }
            }
            Divider()
            Button("Custom…") {
                showsCustomLeadTime = true
                if reminderMinutesPrior == nil {
                    reminderMinutesPrior = DueDateEditorRules.defaultMinutesPrior
                }
            }
        } label: {
            HStack(spacing: 7) {
                Text(DueDateEditorRules.reminderLeadTimeLabel(
                    minutes: reminderMinutesPrior ?? DueDateEditorRules.defaultMinutesPrior
                ))
                    .lineLimit(1)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundColor(.textSecondary)
            }
            .font(.system(size: 12, weight: .medium))
            .foregroundColor(.textPrimary)
            .padding(.horizontal, 10)
            .frame(minHeight: 28)
            .background(Color.textSecondary.opacity(0.10))
            .cornerRadius(7)
            .overlay(
                RoundedRectangle(cornerRadius: 7)
                    .stroke(Color.borderColor, lineWidth: 1)
            )
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .accessibilityLabel("Alert timing")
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
        let minutes = reminderMinutesPrior ?? DueDateEditorRules.defaultMinutesPrior
        reminderMinutesPrior = minutes
        showsCustomLeadTime = !DueDateEditorRules.isPresetReminderLeadTime(minutes)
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
