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
        self.adaptiveTypography(size: 20, weight: .bold, workspaceSize: 16, workspaceWeight: .semibold)
            .foregroundColor(.textPrimary)
    }
    
    func subtitleStyle() -> some View {
        self.adaptiveTypography(size: 16, weight: .semibold, workspaceSize: 14, workspaceWeight: .medium)
            .foregroundColor(.textPrimary)
    }
    
    func bodyStyle() -> some View {
        self.adaptiveTypography(size: 14, workspaceSize: 13)
            .foregroundColor(.textPrimary)
    }
    
    func captionStyle() -> some View {
        self.adaptiveTypography(size: 12, workspaceSize: 11)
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
    
    @Environment(\.usesWorkspaceAppearance) private var workspace
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: workspace ? 12 : 14, weight: workspace ? .medium : .semibold))
            .foregroundColor(workspace ? (color ?? theme?.accent ?? fallback) : (color == nil ? (theme?.accentText ?? .white) : .white))
            .padding(.horizontal, workspace ? 11 : 20)
            .padding(.vertical, workspace ? 6 : 10)
            .background((color ?? theme?.accent ?? fallback).opacity(workspace ? (configuration.isPressed ? 0.20 : 0.12) : (configuration.isPressed ? 0.8 : 1.0)))
            .cornerRadius(CornerRadius.button)
            .scaleEffect(configuration.isPressed ? 0.97 : 1.0)
            .animation(workspace && reduceMotion ? nil : .easeOut(duration: 0.15), value: configuration.isPressed)
    }
}

struct SecondaryButtonStyle: ButtonStyle {
    @Environment(\.listTheme) private var theme

    @Environment(\.usesWorkspaceAppearance) private var workspace
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: workspace ? 12 : 14, weight: .medium))
            .foregroundColor(theme?.accent ?? .primaryBlue)
            .padding(.horizontal, workspace ? 11 : 20)
            .padding(.vertical, workspace ? 6 : 10)
            .background((theme?.color ?? .primaryBlue).opacity(configuration.isPressed ? 0.2 : 0.1))
            .cornerRadius(CornerRadius.button)
            .scaleEffect(configuration.isPressed ? 0.97 : 1.0)
            .animation(workspace && reduceMotion ? nil : .easeOut(duration: 0.15), value: configuration.isPressed)
    }
}

struct GhostButtonStyle: ButtonStyle {
    @Environment(\.usesWorkspaceAppearance) private var workspace
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: workspace ? 12 : 14, weight: .medium))
            .foregroundColor(.textSecondary)
            .padding(.horizontal, workspace ? 11 : 20)
            .padding(.vertical, workspace ? 6 : 10)
            .opacity(configuration.isPressed ? 0.5 : 1.0)
    }
}

struct DangerButtonStyle: ButtonStyle {
    @Environment(\.usesWorkspaceAppearance) private var workspace
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: workspace ? 12 : 14, weight: workspace ? .medium : .semibold))
            .foregroundColor(.white)
            .padding(.horizontal, workspace ? 11 : 20)
            .padding(.vertical, workspace ? 6 : 10)
            .background(Color.primaryRed.opacity(configuration.isPressed ? 0.8 : 1.0))
            .cornerRadius(CornerRadius.button)
            .scaleEffect(configuration.isPressed ? 0.97 : 1.0)
            .animation(workspace && reduceMotion ? nil : .easeOut(duration: 0.15), value: configuration.isPressed)
    }
}

// MARK: - Card Modifier

extension View {
    func cardStyle() -> some View {
        self
            .padding(Spacing.md)
            .listThemeSurface(.inner, radius: CornerRadius.card, borderWidth: 0.5)
    }
    
    func solidPanelStyle(cornerRadius: CGFloat = CornerRadius.window, borderWidth: CGFloat = 1.5,
                         castsShadow: Bool = true) -> some View {
        self.modifier(PanelSurface(cornerRadius: cornerRadius, borderWidth: borderWidth, castsShadow: castsShadow))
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

private struct PanelSurface: ViewModifier {
    let cornerRadius: CGFloat
    let borderWidth: CGFloat
    let castsShadow: Bool
    @Environment(\.usesWorkspaceAppearance) private var workspace
    func body(content: Content) -> some View {
        Group {
            if workspace {
                content.background(WorkspaceSurface(kind: .window))
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                    .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.primary.opacity(0.09), lineWidth: 0.5))
            } else {
                content.listThemeSurface(.outer, radius: cornerRadius, borderWidth: borderWidth)
            }
        }
        .shadow(color: castsShadow ? .black.opacity(workspace ? 0.09 : 0.22) : .clear,
                radius: workspace ? 12 : 24, x: 0, y: workspace ? 5 : 12)
    }
}
