import SwiftUI

extension Color {
    static let primaryRed = Color(hex: "#FF3B30")
    static let primaryBlue = Color(hex: "#007AFF")
    static let primaryGreen = Color(hex: "#34C759")
    static let primaryOrange = Color(hex: "#FF9500")
    static let primaryYellow = Color(hex: "#FFCC00")
    
    static let urgentBadge = Color.primaryRed
    static let habitBadge = Color.primaryGreen
    
    static let mustDoColor = Color(hex: "#FF3B30")
    static let wantToColor = Color(hex: "#007AFF")
    
    static let habitReadingColor = Color(hex: "#FF9500")
    static let habitExerciseColor = Color(hex: "#34C759")
    static let habitMeditationColor = Color(hex: "#AF52DE")
    static let habitStudyColor = Color(hex: "#007AFF")
    static let habitCreativeColor = Color(hex: "#FF2D55")
    static let habitOtherColor = Color(hex: "#8E8E93")
    
    static let appBackground = Color(nsColor: .windowBackgroundColor)
    static let cardBackground = Color(nsColor: .controlBackgroundColor)
    static let borderColor = Color(nsColor: .separatorColor)
    static let textPrimary = Color(nsColor: .labelColor)
    static let textSecondary = Color(nsColor: .secondaryLabelColor)
    
    init(hex: String) {
        let hex = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        var int: UInt64 = 0
        Scanner(string: hex).scanHexInt64(&int)
        let r = Double((int >> 16) & 0xFF) / 255.0
        let g = Double((int >> 8) & 0xFF) / 255.0
        let b = Double(int & 0xFF) / 255.0
        self.init(red: r, green: g, blue: b)
    }
}

extension Color {
    static func habitColor(for category: HabitCategory) -> Color {
        switch category {
        case .reading: return .habitReadingColor
        case .exercise: return .habitExerciseColor
        case .meditation: return .habitMeditationColor
        case .study: return .habitStudyColor
        case .creative: return .habitCreativeColor
        case .other: return .habitOtherColor
        }
    }
}
