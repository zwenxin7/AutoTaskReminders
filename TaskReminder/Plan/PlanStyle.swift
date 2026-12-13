import SwiftUI

/// The Plan window's look, shared by everything it opens: sheets, panels, toasts and nudges.
/// The Plan window is always light, so its sheets are too.
enum PlanStyle {
    static let ink = Color(hex: PlanPalette.ink)
    static let page = Color(hex: PlanPalette.page)
    static let card = Color.white
    static let secondary = Color(hex: PlanPalette.ink).opacity(0.58)
    static let tertiary = Color(hex: PlanPalette.ink).opacity(0.40)
    static let hairline = Color(hex: PlanPalette.ink).opacity(0.10)
    static let field = Color(hex: PlanPalette.ink).opacity(0.05)
    static let warning = Color(hex: PlanPalette.short.text)
    static let warningFill = Color(hex: PlanPalette.short.fill)
    static let good = Color(hex: PlanPalette.onPace.text)
    static let goodFill = Color(hex: PlanPalette.onPace.fill)
    static let radius: CGFloat = 18
    static let controlRadius: CGFloat = 10

    static func display(_ size: CGFloat) -> Font { .system(size: size, weight: .semibold, design: .serif) }
    static func digits(_ size: CGFloat, weight: Font.Weight = .regular) -> Font {
        .system(size: size, weight: weight).monospacedDigit()
    }
    static let label = Font.system(size: 11, weight: .semibold)
    static let body = Font.system(size: 13)
}

/// A white rounded card on the Plan page.
struct PlanPanel<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        content
            .padding(.horizontal, 16).padding(.vertical, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: PlanStyle.radius, style: .continuous).fill(PlanStyle.card))
            .shadow(color: PlanStyle.ink.opacity(0.05), radius: 6, y: 2)
    }
}

/// A capsule button in the given colors.
struct PlanPillStyle: ButtonStyle {
    var text: Color
    var fill: Color

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: .semibold))
            .foregroundColor(text)
            .padding(.horizontal, 12).padding(.vertical, 6)
            .background(Capsule().fill(fill))
            .opacity(configuration.isPressed ? 0.75 : 1)
            .contentShape(Capsule())
    }
}

/// Dark filled: the one main action.
struct PlanPrimaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .semibold))
            .foregroundColor(.white)
            .padding(.horizontal, 16).padding(.vertical, 8)
            .background(Capsule().fill(PlanStyle.ink))
            .opacity(!isEnabled ? 0.35 : configuration.isPressed ? 0.8 : 1)
            .contentShape(Capsule())
    }
}

/// Outlined: Cancel, Not now and other secondary actions.
struct PlanSecondaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .medium))
            .foregroundColor(PlanStyle.ink)
            .padding(.horizontal, 16).padding(.vertical, 8)
            .background(PlanOutlinedCapsule())
            .opacity(configuration.isPressed ? 0.7 : 1)
            .contentShape(Capsule())
    }
}

/// A pill-shaped segmented switch, like Spread | Hours.
struct PlanSegmented<Value: Hashable>: View {
    let options: [(value: Value, title: String)]
    @Binding var selection: Value

    var body: some View {
        HStack(spacing: 2) {
            ForEach(Array(options.enumerated()), id: \.offset) { _, option in
                let isOn = option.value == selection
                Button { selection = option.value } label: {
                    Text(option.title).font(.system(size: 12, weight: .semibold))
                        .lineLimit(1).fixedSize()
                        .foregroundColor(isOn ? .white : PlanStyle.ink)
                        .padding(.horizontal, 14).padding(.vertical, 6)
                        .frame(maxWidth: .infinity)
                        .background(Capsule().fill(isOn ? PlanStyle.ink : Color.clear))
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isOn ? [.isButton, .isSelected] : .isButton)
            }
        }
        .padding(3)
        .background(Capsule().fill(PlanStyle.field))
    }
}

/// A small selectable chip, for quick dates and efforts.
struct PlanChip: View {
    let title: String
    let isOn: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title).font(PlanStyle.digits(12, weight: .medium))
                .foregroundColor(isOn ? .white : PlanStyle.ink)
                .padding(.horizontal, 11).padding(.vertical, 5)
                .background(Capsule().fill(isOn ? PlanStyle.ink : PlanStyle.field))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isOn ? [.isButton, .isSelected] : .isButton)
    }
}

/// A labelled group in a Plan sheet.
struct PlanFieldGroup<Content: View>: View {
    let label: String
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(label.uppercased()).font(PlanStyle.label).tracking(0.6).foregroundColor(PlanStyle.secondary)
            content
        }
    }
}

/// A text field in the Plan look.
struct PlanTextField: View {
    let placeholder: String
    @Binding var text: String
    var icon: String? = nil

    var body: some View {
        HStack(spacing: 7) {
            if let icon { Image(systemName: icon).font(.system(size: 12)).foregroundColor(PlanStyle.tertiary) }
            TextField(placeholder, text: $text).textFieldStyle(.plain).font(PlanStyle.body)
        }
        .padding(.horizontal, 11).padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: PlanStyle.controlRadius, style: .continuous).fill(PlanStyle.field))
        .overlay(RoundedRectangle(cornerRadius: PlanStyle.controlRadius, style: .continuous).strokeBorder(PlanStyle.hairline))
    }
}

/// The page every Plan sheet sits on: the Plan colors, always light.
struct PlanSheetSurface: ViewModifier {
    var width: CGFloat = 460
    func body(content: Content) -> some View {
        content
            .padding(24)
            .frame(width: width, alignment: .leading)
            .background(PlanStyle.page)
            .foregroundColor(PlanStyle.ink)
            .environment(\.colorScheme, .light)
            .tint(PlanStyle.ink)
    }
}

/// A capsule with a thin border, drawn as two fills so the ends stay round at any scale.
struct PlanOutlinedCapsule: View {
    var border: Color = PlanStyle.ink.opacity(0.22)
    var fill: Color = PlanStyle.card
    var body: some View {
        ZStack {
            Capsule().fill(border)
            Capsule().fill(fill).padding(1)
        }
    }
}
