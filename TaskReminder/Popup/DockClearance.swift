import AppKit

/// The user's Dock settings. macOS has no public API for the Dock's size, and `visibleFrame`
/// leaves out a Dock that hides (auto-hide, or a full-screen Space) even though it still slides
/// over that edge. The Dock's own preferences say where it is and how big it gets.
struct DockSettings: Equatable {
    enum Edge: String { case bottom, left, right }

    /// Measured on macOS 26: 59 point icons reserve 70 points. One more for safety.
    static let padding: CGFloat = 12

    var edge: Edge = .bottom
    var tileSize: CGFloat = 64
    /// Icon size under the pointer when magnification is on.
    var magnifiedSize: CGFloat? = nil

    var thickness: CGFloat { tileSize + Self.padding }
    /// How far magnified icons rise past the Dock's resting edge.
    var magnificationRise: CGFloat { max(0, (magnifiedSize ?? tileSize) - tileSize) }

    static func current() -> DockSettings {
        guard let defaults = UserDefaults(suiteName: "com.apple.dock") else { return DockSettings() }
        var settings = DockSettings()
        if let raw = defaults.string(forKey: "orientation"), let edge = Edge(rawValue: raw) {
            settings.edge = edge
        }
        if let tile = defaults.object(forKey: "tilesize") as? NSNumber {
            settings.tileSize = min(max(CGFloat(tile.doubleValue), 16), 128)
        }
        if defaults.bool(forKey: "magnification") {
            let large = (defaults.object(forKey: "largesize") as? NSNumber)?.doubleValue ?? 128
            settings.magnifiedSize = min(max(CGFloat(large), settings.tileSize), 128)
        }
        return settings
    }

    /// The part of the screen the Dock never covers, whether it is shown, hidden or magnified.
    func clearArea(screenFrame: NSRect, visibleFrame: NSRect) -> NSRect {
        var area = visibleFrame
        switch edge {
        case .bottom:
            let minY = max(visibleFrame.minY, screenFrame.minY + thickness) + magnificationRise
            area.origin.y = minY
            area.size.height = visibleFrame.maxY - minY
        case .left:
            let minX = max(visibleFrame.minX, screenFrame.minX + thickness) + magnificationRise
            area.origin.x = minX
            area.size.width = visibleFrame.maxX - minX
        case .right:
            let maxX = min(visibleFrame.maxX, screenFrame.maxX - thickness) - magnificationRise
            area.size.width = maxX - visibleFrame.minX
        }
        return area
    }
}
