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
    var color: Color = .primaryGreen
    
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 14, weight: .semibold))
            .foregroundColor(.white)
            .padding(.horizontal, 20)
            .padding(.vertical, 10)
            .background(color.opacity(configuration.isPressed ? 0.8 : 1.0))
            .cornerRadius(CornerRadius.button)
            .scaleEffect(configuration.isPressed ? 0.97 : 1.0)
            .animation(.easeOut(duration: 0.15), value: configuration.isPressed)
    }
}

struct SecondaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 14, weight: .medium))
            .foregroundColor(.primaryBlue)
            .padding(.horizontal, 20)
            .padding(.vertical, 10)
            .background(Color.primaryBlue.opacity(configuration.isPressed ? 0.2 : 0.1))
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
            .background(Color.cardBackground)
            .cornerRadius(CornerRadius.card)
            .overlay(
                RoundedRectangle(cornerRadius: CornerRadius.card)
                    .stroke(Color.borderColor, lineWidth: 0.5)
            )
    }
    
    func solidPanelStyle(cornerRadius: CGFloat = CornerRadius.window, borderWidth: CGFloat = 1.5) -> some View {
        self
            .background(Color.cardBackground)
            .cornerRadius(cornerRadius)
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius)
                    .stroke(Color.borderColor, lineWidth: borderWidth)
            )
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
