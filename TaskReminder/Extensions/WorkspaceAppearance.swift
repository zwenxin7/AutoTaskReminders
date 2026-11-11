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

extension View {
    func workspaceAppearance() -> some View {
        environment(\.usesWorkspaceAppearance, true).tint(.primaryBlue)
    }

    func adaptiveTypography(size: CGFloat, weight: Font.Weight = .regular,
                            workspaceSize: CGFloat, workspaceWeight: Font.Weight = .regular) -> some View {
        modifier(WorkspaceTypography(size: size, weight: weight, workspaceSize: workspaceSize, workspaceWeight: workspaceWeight))
    }
}
