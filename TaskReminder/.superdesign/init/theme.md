# Token summary

Native macOS system font; 12px captions, 14px body, 16px subtitles, 20px headings; spacing 4/8/12/16/24/32px; window/card/button/input radius 16/12/8/6px. System light/dark window and control backgrounds, label and secondary label colors. Blue #007AFF, green #34C759, orange #FF9500, red #FF3B30. Reminders-list themes supply each list color.

# Raw sources
## Extensions/Color+Theme.swift
```swift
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