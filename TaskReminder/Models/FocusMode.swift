import Foundation

/// Light, dark, or whatever the Mac uses. Dark is the default: calm in a dim room and readable from afar.
enum FocusModeAppearance: String, Codable, CaseIterable, Identifiable {
    case light, dark, matchMac
    var id: String { rawValue }
    var title: String {
        switch self {
        case .light: return "Light"
        case .dark: return "Dark"
        case .matchMac: return "Match Mac"
        }
    }

    func isDark(macIsDark: Bool) -> Bool {
        switch self {
        case .light: return false
        case .dark: return true
        case .matchMac: return macIsDark
        }
    }
}

/// The form the full-screen timer takes. Each one shows the current phase's time left.
enum FocusModeStyle: String, Codable, CaseIterable, Identifiable {
    case flip, hourglass, tide, sunset, candle, minutes, words
    var id: String { rawValue }
    var title: String {
        switch self {
        case .flip: return "Flip"
        case .hourglass: return "Hourglass"
        case .tide: return "Tide"
        case .sunset: return "Sunset"
        case .candle: return "Candle"
        case .minutes: return "Minutes"
        case .words: return "Words"
        }
    }
    var note: String {
        switch self {
        case .flip: return "Cards that flip"
        case .hourglass: return "Sand runs down"
        case .tide: return "The water goes out"
        case .sunset: return "Sets as time ends"
        case .candle: return "Burns down"
        case .minutes: return "A dot per minute"
        case .words: return "Time left in words"
        }
    }
    /// Styles whose shape already shows progress don't also need the bar along the bottom.
    var showsProgressBar: Bool { self == .flip || self == .words }
}

/// One choice for every task, kept until the user changes it.
struct FocusModeTheme: Codable, Equatable {
    static let defaultsKey = "focusModeTheme"
    var appearance: FocusModeAppearance = .dark
    var style: FocusModeStyle = .flip

    static func load(_ defaults: UserDefaults = .standard) -> FocusModeTheme {
        guard let data = defaults.data(forKey: defaultsKey),
              let theme = try? JSONDecoder().decode(FocusModeTheme.self, from: data) else { return FocusModeTheme() }
        return theme
    }

    func save(_ defaults: UserDefaults = .standard) {
        if let data = try? JSONEncoder().encode(self) { defaults.set(data, forKey: Self.defaultsKey) }
    }
}

/// What focus mode shows for a session, derived from the same item and clock the pill uses.
struct FocusModeReading: Equatable {
    enum Kind: Equatable { case work, rest, paused, alert }

    var kind: Kind
    /// The current phase's time left (Pomodoro) or the time worked (Simple).
    var shownTime: TimeInterval
    /// Share of the current phase still left, 0...1. Simple timers count down the planned or estimated time.
    var remainingFraction: Double
    var isCountdown: Bool
    var phase: FocusTimerPhase?
    var phaseDuration: TimeInterval
    var elapsedInPhase: TimeInterval

    init(item: MiniProgressItem) {
        let clock = item.focusTimer
        isCountdown = clock != nil
        phase = clock?.phase
        if let clock, !clock.phase.isRunning { kind = .alert }
        else if item.isPaused { kind = .paused }
        else if clock?.phase == .rest { kind = .rest }
        else { kind = .work }
        if let clock {
            shownTime = clock.phase.isRunning ? clock.remaining : 0
            remainingFraction = clock.phase.isRunning ? 1 - clock.phaseProgress : 0
            phaseDuration = clock.phaseDuration
            elapsedInPhase = clock.phase.isRunning ? clock.phaseDuration - clock.remaining : clock.phaseDuration
        } else {
            let planned = TimeInterval(max(1, item.scheduledWorkMinutes ?? item.estimatedMinutes) * 60)
            shownTime = item.elapsedTime
            remainingFraction = min(max(1 - item.elapsedTime / planned, 0), 1)
            phaseDuration = planned
            elapsedInPhase = min(item.elapsedTime, planned)
        }
    }

    var isRunning: Bool { kind == .work || kind == .rest }

    /// The same digits the pill shows: "44:56", or "1:02:03" past an hour.
    var clockText: String { MiniProgressPetState.formatTime(shownTime) }
}

/// The Minutes style: one dot per minute of the phase.
enum FocusMinuteDot: Equatable {
    case spent, current(remaining: Double), left

    static func dots(phaseDuration: TimeInterval, elapsed: TimeInterval) -> [FocusMinuteDot] {
        let count = max(1, Int((phaseDuration / 60).rounded()))
        let minutes = min(Double(count), max(0, elapsed / 60))
        let current = Int(minutes.rounded(.down))
        return (0..<count).map { index in
            if index < current { return .spent }
            if index == current { return .current(remaining: 1 - (minutes - Double(current))) }
            return .left
        }
    }
}

/// The Words style: the time left as a sentence, with the number in the accent color.
enum FocusModeWords {
    private static let ones = ["zero", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten",
                               "eleven", "twelve", "thirteen", "fourteen", "fifteen", "sixteen", "seventeen",
                               "eighteen", "nineteen"]
    private static let tens = ["", "", "twenty", "thirty", "forty", "fifty"]

    static func number(_ value: Int) -> String {
        guard value >= 20 else { return ones[max(0, value)] }
        let ten = tens[min(value / 10, 5)]
        return value % 10 == 0 ? ten : "\(ten)-\(ones[value % 10])"
    }

    static func minutes(_ value: Int) -> String {
        if value >= 60 {
            let hours = value / 60, rest = value % 60
            let head = hours == 1 ? "an hour" : "\(number(hours)) hours"
            return rest == 0 ? head : "\(head) and \(minutes(rest))"
        }
        return "\(number(value)) minute\(value == 1 ? "" : "s")"
    }

    /// `accent` is the part shown in the accent color, `lead` and `trail` sit around it.
    static func sentence(for reading: FocusModeReading) -> (lead: String, accent: String, trail: String) {
        if reading.kind == .alert {
            return reading.phase == .workComplete ? ("Time for a ", "break", "") : ("Break’s ", "over", "")
        }
        if !reading.isCountdown {
            let worked = Int(reading.shownTime / 60)
            return worked < 1 ? ("Just ", "started", "") : ("", capitalized(minutes(worked)), " in")
        }
        let onBreak = reading.phase == .rest
        if reading.shownTime < 60 { return ("Under ", "a minute", onBreak ? " of break left" : " left") }
        let left = Int((reading.shownTime / 60).rounded(.up))
        return ("", capitalized(minutes(left)), onBreak ? " of break left" : " left")
    }

    private static func capitalized(_ text: String) -> String { text.prefix(1).uppercased() + text.dropFirst() }
}
