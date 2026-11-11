import SwiftUI

/// Apple Reminders owns the colors. This cache only keeps the last successfully read value
/// available while EventKit is offline; a task never stores a copy of its list color.
@MainActor
final class ListThemeStore: ObservableObject {
    static let shared = ListThemeStore()
    static let presets = ["#5B8DEF", "#34C759", "#FF9500", "#AF52DE", "#FF3B30", "#00A7A7"]

    @Published private(set) var colors: [String: String]
    @Published private(set) var lists: [String: ReminderListSnapshot] = [:]
    @Published private(set) var applyingIDs: Set<String> = []
    private let defaults: UserDefaults
    private let cacheKey = "appleReminderListColors"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        colors = defaults.dictionary(forKey: cacheKey) as? [String: String] ?? [:]
        colors = colors.filter { Self.validHex($0.value) }
    }

    static func validHex(_ hex: String) -> Bool {
        hex.range(of: "^#[0-9A-Fa-f]{6}$", options: .regularExpression) != nil
    }

    func colorHex(for listID: String?) -> String? {
        guard let listID else { return nil }
        return colors[listID]
    }

    func receive(_ snapshots: [ReminderListSnapshot]) {
        let updatedLists = Dictionary(uniqueKeysWithValues: snapshots.map { ($0.calendarIdentifier, $0) })
        if updatedLists != lists { lists = updatedLists }
        var updatedColors = colors
        for snapshot in snapshots where Self.validHex(snapshot.colorHex) && !applyingIDs.contains(snapshot.calendarIdentifier) {
            updatedColors[snapshot.calendarIdentifier] = snapshot.colorHex.uppercased()
        }
        if updatedColors != colors {
            colors = updatedColors
            persist()
        }
    }

    func refresh(using service: any ReminderListAppearanceServicing) async throws {
        receive(try await service.fetchAllLists())
    }

    func apply(_ colorHex: String, to listID: String, using service: any ReminderListAppearanceServicing) async throws {
        guard Self.validHex(colorHex) else { throw ReminderStoreError.invalidColor }
        guard lists[listID]?.isColorEditable == true else { throw ReminderStoreError.listColorNotEditable }
        guard applyingIDs.insert(listID).inserted else { return }
        defer { applyingIDs.remove(listID) }
        // Only the read-back value becomes the live theme. A failed save leaves the cache alone.
        let saved = try await service.updateListColor(withID: listID, colorHex: colorHex)
        guard saved.calendarIdentifier == listID else { throw ReminderStoreError.listNotFound }
        guard Self.validHex(saved.colorHex) else { throw ReminderStoreError.invalidColor }
        lists[listID] = saved
        colors[listID] = saved.colorHex.uppercased()
        persist()
    }

    private func persist() { defaults.set(colors, forKey: cacheKey) }
}

struct ListThemeTokens {
    let colorHex: String
    let colorScheme: ColorScheme

    var color: Color { Color(hex: colorHex) }
    var outerOpacity: Double { colorScheme == .dark ? 0.20 : 0.12 }
    var innerOpacity: Double { colorScheme == .dark ? 0.12 : 0.08 }

    // Legible accent for both built-in presets and arbitrary very bright/dark choices.
    var accent: Color {
        let raw = Self.components(colorHex)
        let base = colorScheme == .dark ? [31.0, 31, 31] : [255.0, 255, 255]
        let outer = zip(base, raw).map { $0 * (1 - outerOpacity) + $1 * outerOpacity }
        let inner = zip(base, raw).map { $0 * (1 - innerOpacity) + $1 * innerOpacity }
        let target = colorScheme == .dark ? [255.0, 255, 255] : [0.0, 0, 0]
        for step in 0...100 {
            let amount = Double(step) / 100
            let adjusted = zip(raw, target).map { $0 * (1 - amount) + $1 * amount }
            if Self.contrast(adjusted, outer) >= 4.5 && Self.contrast(adjusted, inner) >= 4.5 {
                return Color(red: adjusted[0] / 255, green: adjusted[1] / 255, blue: adjusted[2] / 255)
            }
        }
        return colorScheme == .dark ? .white : .black
    }

    var accentText: Color { colorScheme == .dark ? .black : .white }

    private static func components(_ hex: String) -> [Double] {
        let value = UInt32(hex.dropFirst(), radix: 16) ?? 0
        return [Double((value >> 16) & 255), Double((value >> 8) & 255), Double(value & 255)]
    }

    private static func luminance(_ rgb: [Double]) -> Double {
        zip(rgb, [0.2126, 0.7152, 0.0722]).reduce(0) { result, pair in
            let c = pair.0 / 255
            let linear = c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
            return result + linear * pair.1
        }
    }

    private static func contrast(_ a: [Double], _ b: [Double]) -> Double {
        let x = luminance(a), y = luminance(b)
        return (max(x, y) + 0.05) / (min(x, y) + 0.05)
    }
}

private struct ListThemeKey: EnvironmentKey {
    static let defaultValue: ListThemeTokens? = nil
}

extension EnvironmentValues {
    var listTheme: ListThemeTokens? {
        get { self[ListThemeKey.self] }
        set { self[ListThemeKey.self] = newValue }
    }
}

private struct ListThemeContext: ViewModifier {
    let listID: String?
    @ObservedObject private var store = ListThemeStore.shared
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        let tokens = store.colorHex(for: listID).map { ListThemeTokens(colorHex: $0, colorScheme: scheme) }
        content
            .environment(\.listTheme, tokens)
            .tint(tokens?.accent ?? .primaryBlue)
    }
}

enum ListThemeSurfaceLevel { case outer, inner }

private struct ListThemeSurface: ViewModifier {
    let level: ListThemeSurfaceLevel
    let radius: CGFloat
    let borderWidth: CGFloat
    @Environment(\.listTheme) private var theme
    @Environment(\.usesWorkspaceAppearance) private var workspace
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        let tintOpacity = workspace ? (scheme == .dark ? 0.075 : 0.045) : (level == .outer ? theme?.outerOpacity : theme?.innerOpacity)
        content
            .background {
                Group {
                    if workspace { WorkspaceSurface(kind: level == .outer ? .panel : .inset) }
                    else { Color.cardBackground }
                }
                    .overlay {
                        RoundedRectangle(cornerRadius: radius)
                            .fill(theme?.color.opacity(tintOpacity ?? 0) ?? .clear)
                    }
            }
            .clipShape(RoundedRectangle(cornerRadius: radius))
            .overlay {
                RoundedRectangle(cornerRadius: radius)
                    .strokeBorder(workspace
                        ? Color.primary.opacity(contrast == .increased ? 0.30 : 0.09)
                        : (theme?.accent.opacity(0.35) ?? Color.borderColor), lineWidth: workspace ? 0.5 : borderWidth)
            }
    }
}

extension View {
    func listTheme(_ listID: String?) -> some View { modifier(ListThemeContext(listID: listID)) }
    func listThemeSurface(_ level: ListThemeSurfaceLevel, radius: CGFloat = CornerRadius.card, borderWidth: CGFloat = 1) -> some View {
        modifier(ListThemeSurface(level: level, radius: radius, borderWidth: borderWidth))
    }
}
