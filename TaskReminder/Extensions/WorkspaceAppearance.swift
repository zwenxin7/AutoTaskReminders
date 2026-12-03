import SwiftUI

// The workspace windows share the edge calendar's quiet surfaces. Reminder
// popups keep their existing emphasis and layout unless they opt in explicitly.
private struct WorkspaceAppearanceKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var usesWorkspaceAppearance: Bool {
        get { self[WorkspaceAppearanceKey.self] }
        set { self[WorkspaceAppearanceKey.self] = newValue }
    }
}

enum WorkspaceSurfaceKind { case window, toolbar, panel, inset }

struct WorkspaceSurface: View {
    var kind: WorkspaceSurfaceKind = .panel
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Group {
            if reduceTransparency {
                (kind == .window ? Color.appBackground : Color.cardBackground)
            } else if kind == .window {
                Rectangle().fill(.ultraThinMaterial)
            } else if kind == .toolbar {
                Rectangle().fill(.thinMaterial)
            } else {
                Color(nsColor: .controlBackgroundColor)
                    .opacity(kind == .inset ? (scheme == .dark ? 0.35 : 0.48) : (scheme == .dark ? 0.60 : 0.70))
            }
        }
        .allowsHitTesting(false)
    }
}

struct WorkspaceDivider: View {
    @Environment(\.colorSchemeContrast) private var contrast
    var body: some View {
        Rectangle().fill(Color.primary.opacity(contrast == .increased ? 0.30 : 0.09)).frame(height: 0.5)
            .accessibilityHidden(true).allowsHitTesting(false)
    }
}

private struct WorkspaceTypography: ViewModifier {
    let size: CGFloat
    let weight: Font.Weight
    let workspaceSize: CGFloat
    let workspaceWeight: Font.Weight
    @Environment(\.usesWorkspaceAppearance) private var workspace

    func body(content: Content) -> some View {
        content.font(.system(size: workspace ? workspaceSize : size, weight: workspace ? workspaceWeight : weight))
    }
}

struct WorkspaceControlStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: .medium))
            .padding(.horizontal, 9).frame(minHeight: 28)
            .background(Color.primary.opacity(configuration.isPressed ? 0.10 : 0.035), in: RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.primary.opacity(0.09), lineWidth: 0.5))
            .contentShape(Rectangle())
    }
}

/// One labeled pill for actions. Tinted is the main action of a row or card; quiet is for
/// secondary links and icon actions, which show their shape on hover.
struct PillButtonStyle: ButtonStyle {
    enum Kind { case tinted, quiet }
    enum Size { case regular, small }

    var kind: Kind = .tinted
    var size: Size = .small
    /// Gray text for Skip, Cancel and dismiss buttons.
    var isSecondary = false

    func makeBody(configuration: Configuration) -> some View {
        PillButton(configuration: configuration, style: self)
    }

    private struct PillButton: View {
        let configuration: ButtonStyleConfiguration
        let style: PillButtonStyle
        @State private var isHovered = false
        @Environment(\.isEnabled) private var isEnabled
        @Environment(\.colorScheme) private var colorScheme
        @Environment(\.colorSchemeContrast) private var contrast
        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        private var accent: Color { EdgePlanningStyle.accent(colorScheme) }
        private var isActive: Bool { isEnabled && (isHovered || configuration.isPressed) }

        private var fill: Color {
            switch style.kind {
            case .tinted:
                return Color.primaryBlue.opacity(configuration.isPressed ? 0.26 : isActive ? 0.20 : 0.14)
            case .quiet:
                return Color.primary.opacity(configuration.isPressed ? 0.10 : isActive ? 0.06 : 0)
            }
        }

        var body: some View {
            configuration.label
                .labelStyle(PillLabelStyle())
                .font(.system(size: 12, weight: .medium))
                .lineLimit(1).fixedSize()
                .foregroundColor(style.isSecondary ? .textSecondary : accent)
                .padding(.horizontal, style.size == .regular ? 12 : 9)
                .frame(minWidth: style.size == .regular ? 28 : 22, minHeight: style.size == .regular ? 28 : 22)
                .background(fill, in: Capsule())
                .overlay {
                    if contrast == .increased && style.kind == .tinted {
                        Capsule().strokeBorder(accent.opacity(0.5), lineWidth: 0.5)
                    }
                }
                .contentShape(Capsule())
                .opacity(isEnabled ? 1 : 0.45)
                .onHover { isHovered = $0 }
                .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: isActive)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: configuration.isPressed)
        }
    }

    private struct PillLabelStyle: LabelStyle {
        func makeBody(configuration: Configuration) -> some View {
            HStack(spacing: 4) {
                configuration.icon.font(.system(size: 9, weight: .bold)).imageScale(.medium)
                configuration.title
            }
        }
    }
}

extension View {
    func workspaceAppearance() -> some View {
        environment(\.usesWorkspaceAppearance, true).tint(.primaryBlue)
    }

    func adaptiveTypography(size: CGFloat, weight: Font.Weight = .regular,
                            workspaceSize: CGFloat, workspaceWeight: Font.Weight = .regular) -> some View {
        modifier(WorkspaceTypography(size: size, weight: weight, workspaceSize: workspaceSize, workspaceWeight: workspaceWeight))
    }
}
