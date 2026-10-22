import Foundation

enum PopupSize: String, CaseIterable, Codable {
    case small, medium, large
}

struct DNDSlot: Codable, Identifiable, Equatable {
    var id = UUID()
    var dayOfWeek: Int?
    var startMinutes: Int
    var endMinutes: Int
}

class SettingsModel: ObservableObject, Codable {
    @Published var daysBeforeDeadline: Int = 3
    @Published var reminderIntervalMinutes: Int = 60
    @Published var snoozeDelayMinutes: Int = 15
    @Published var minPriority: TaskPriority = .low
    @Published var onlyMustDo: Bool = false
    @Published var syncedListIDs: [String] = []
    
    @Published var activeTimeStartMinutes: Int? = 0
    @Published var activeTimeEndMinutes: Int? = 1439
    @Published var dndSlots: [DNDSlot] = []
    @Published var weekendMode: Bool = true
    @Published var detectHolidays: Bool = true
    @Published var manualHolidays: [DateInterval] = []
    
    @Published var remindHabitsOnWeekends: Bool = true
    @Published var remindHabitsWhenFree: Bool = true
    @Published var freeDayExtraReminders: Int = 2
    @Published var habitReminderIntervalMinutes: Int = 240
    @Published var quickTodoRemindersEnabled: Bool = true
    @Published var quickTodoReminderIntervalMinutes: Int = 30
    @Published var behaviorTrackingEnabled: Bool = true
    
    @Published var popupSize: PopupSize = .large
    @Published var soundEnabled: Bool = true
    @Published var soundVolume: Double = 0.7
    @Published var selectedSoundName: String = "default"
    @Published var hapticEnabled: Bool = true
    @Published var celebrationEnabled: Bool = true
    
    @Published var globalHotkeyKeyCode: Int? = nil
    @Published var globalHotkeyModifiers: Int? = nil
    
    init() {}
    
    enum CodingKeys: String, CodingKey {
        case daysBeforeDeadline, reminderIntervalMinutes, snoozeDelayMinutes
        case snoozeDefaultVersion
        case minPriority, onlyMustDo, syncedListIDs
        case activeTimeStartMinutes, activeTimeEndMinutes, dndSlots
        case activeHoursDefaultVersion
        case weekendMode, detectHolidays, manualHolidays
        case remindHabitsOnWeekends, remindHabitsWhenFree
        case freeDayExtraReminders, habitReminderIntervalMinutes
        case quickTodoRemindersEnabled, quickTodoReminderIntervalMinutes
        case behaviorTrackingEnabled
        case popupSize, soundEnabled, soundVolume, selectedSoundName
        case hapticEnabled, celebrationEnabled
        case globalHotkeyKeyCode, globalHotkeyModifiers
    }
    
    required init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        daysBeforeDeadline = try c.decode(Int.self, forKey: .daysBeforeDeadline)
        reminderIntervalMinutes = try c.decode(Int.self, forKey: .reminderIntervalMinutes)
        let savedSnoozeMinutes = try c.decode(Int.self, forKey: .snoozeDelayMinutes)
        let snoozeDefaultVersion = try c.decodeIfPresent(Int.self, forKey: .snoozeDefaultVersion)
        snoozeDelayMinutes = snoozeDefaultVersion == nil && savedSnoozeMinutes == 30
            ? 15 : savedSnoozeMinutes
        minPriority = try c.decode(TaskPriority.self, forKey: .minPriority)
        onlyMustDo = try c.decode(Bool.self, forKey: .onlyMustDo)
        syncedListIDs = try c.decode([String].self, forKey: .syncedListIDs)
        activeTimeStartMinutes = try c.decodeIfPresent(Int.self, forKey: .activeTimeStartMinutes)
        activeTimeEndMinutes = try c.decodeIfPresent(Int.self, forKey: .activeTimeEndMinutes)
        let activeHoursDefaultVersion = try c.decodeIfPresent(Int.self, forKey: .activeHoursDefaultVersion)
        if activeHoursDefaultVersion == nil,
           activeTimeStartMinutes == 540,
           activeTimeEndMinutes == 1320 || activeTimeEndMinutes == 1439 {
            activeTimeStartMinutes = 0
            activeTimeEndMinutes = 1439
        }
        dndSlots = try c.decode([DNDSlot].self, forKey: .dndSlots)
        weekendMode = try c.decode(Bool.self, forKey: .weekendMode)
        detectHolidays = try c.decode(Bool.self, forKey: .detectHolidays)
        manualHolidays = try c.decode([DateInterval].self, forKey: .manualHolidays)
        remindHabitsOnWeekends = try c.decode(Bool.self, forKey: .remindHabitsOnWeekends)
        remindHabitsWhenFree = try c.decode(Bool.self, forKey: .remindHabitsWhenFree)
        freeDayExtraReminders = try c.decode(Int.self, forKey: .freeDayExtraReminders)
        habitReminderIntervalMinutes = try c.decode(Int.self, forKey: .habitReminderIntervalMinutes)
        quickTodoRemindersEnabled = try c.decodeIfPresent(Bool.self, forKey: .quickTodoRemindersEnabled) ?? true
        quickTodoReminderIntervalMinutes = try c.decodeIfPresent(Int.self, forKey: .quickTodoReminderIntervalMinutes) ?? 30
        behaviorTrackingEnabled = try c.decodeIfPresent(Bool.self, forKey: .behaviorTrackingEnabled) ?? true
        popupSize = try c.decode(PopupSize.self, forKey: .popupSize)
        soundEnabled = try c.decode(Bool.self, forKey: .soundEnabled)
        soundVolume = try c.decode(Double.self, forKey: .soundVolume)
        selectedSoundName = try c.decode(String.self, forKey: .selectedSoundName)
        hapticEnabled = try c.decode(Bool.self, forKey: .hapticEnabled)
        celebrationEnabled = try c.decode(Bool.self, forKey: .celebrationEnabled)
        globalHotkeyKeyCode = try c.decodeIfPresent(Int.self, forKey: .globalHotkeyKeyCode)
        globalHotkeyModifiers = try c.decodeIfPresent(Int.self, forKey: .globalHotkeyModifiers)
    }
    
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(daysBeforeDeadline, forKey: .daysBeforeDeadline)
        try c.encode(reminderIntervalMinutes, forKey: .reminderIntervalMinutes)
        try c.encode(snoozeDelayMinutes, forKey: .snoozeDelayMinutes)
        try c.encode(1, forKey: .snoozeDefaultVersion)
        try c.encode(minPriority, forKey: .minPriority)
        try c.encode(onlyMustDo, forKey: .onlyMustDo)
        try c.encode(syncedListIDs, forKey: .syncedListIDs)
        try c.encodeIfPresent(activeTimeStartMinutes, forKey: .activeTimeStartMinutes)
        try c.encodeIfPresent(activeTimeEndMinutes, forKey: .activeTimeEndMinutes)
        try c.encode(1, forKey: .activeHoursDefaultVersion)
        try c.encode(dndSlots, forKey: .dndSlots)
        try c.encode(weekendMode, forKey: .weekendMode)
        try c.encode(detectHolidays, forKey: .detectHolidays)
        try c.encode(manualHolidays, forKey: .manualHolidays)
        try c.encode(remindHabitsOnWeekends, forKey: .remindHabitsOnWeekends)
        try c.encode(remindHabitsWhenFree, forKey: .remindHabitsWhenFree)
        try c.encode(freeDayExtraReminders, forKey: .freeDayExtraReminders)
        try c.encode(habitReminderIntervalMinutes, forKey: .habitReminderIntervalMinutes)
        try c.encode(quickTodoRemindersEnabled, forKey: .quickTodoRemindersEnabled)
        try c.encode(quickTodoReminderIntervalMinutes, forKey: .quickTodoReminderIntervalMinutes)
        try c.encode(behaviorTrackingEnabled, forKey: .behaviorTrackingEnabled)
        try c.encode(popupSize, forKey: .popupSize)
        try c.encode(soundEnabled, forKey: .soundEnabled)
        try c.encode(soundVolume, forKey: .soundVolume)
        try c.encode(selectedSoundName, forKey: .selectedSoundName)
        try c.encode(hapticEnabled, forKey: .hapticEnabled)
        try c.encode(celebrationEnabled, forKey: .celebrationEnabled)
        try c.encodeIfPresent(globalHotkeyKeyCode, forKey: .globalHotkeyKeyCode)
        try c.encodeIfPresent(globalHotkeyModifiers, forKey: .globalHotkeyModifiers)
    }
}
