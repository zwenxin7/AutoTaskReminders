import AppKit
import SwiftUI

/// While the pill is dragged, outlines where it can go. A side turns solid when the pill reaches it.
/// The window ignores the mouse and never takes focus.
final class PillDragAreaOverlay {
    private let model = PillDragAreaModel()
    private var panel: NSPanel?

    func show(_ area: NSRect, below window: NSWindow) {
        let outset: CGFloat = 6
        let frame = area.insetBy(dx: -outset, dy: -outset)
        let panel = self.panel ?? makePanel()
        model.stops = []
        panel.setFrame(frame, display: true)
        panel.order(.below, relativeTo: window.windowNumber)
    }

    func showStops(left: Bool, right: Bool, top: Bool, bottom: Bool) {
        var stops: Edge.Set = []
        if left { stops.insert(.leading) }
        if right { stops.insert(.trailing) }
        if top { stops.insert(.top) }
        if bottom { stops.insert(.bottom) }
        if model.stops != stops { model.stops = stops }
    }

    func hide() {
        panel?.orderOut(nil)
    }

    private func makePanel() -> NSPanel {
        let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = MiniProgressWindowPolicy.collectionBehavior
        panel.isReleasedWhenClosed = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.contentView = NSHostingView(rootView: PillDragAreaView(model: model))
        self.panel = panel
        return panel
    }
}

private final class PillDragAreaModel: ObservableObject {
    @Published var stops: Edge.Set = []
}

private struct PillDragAreaView: View {
    @ObservedObject var model: PillDragAreaModel
    private let radius = MiniProgressLayout.companionHeight / 2 + 6

    var body: some View {
        RoundedRectangle(cornerRadius: radius)
            .fill(Color.primaryBlue.opacity(0.08))
            .overlay(RoundedRectangle(cornerRadius: radius)
                .strokeBorder(Color.primaryBlue.opacity(0.7), style: StrokeStyle(lineWidth: 1.5, dash: [5, 4])))
            .overlay(stopLines)
            .accessibilityHidden(true)
    }

    /// A solid bar on each side the pill has reached.
    private var stopLines: some View {
        GeometryReader { proxy in
            let inset = radius
            Path { path in
                let rect = CGRect(origin: .zero, size: proxy.size).insetBy(dx: 1.5, dy: 1.5)
                if model.stops.contains(.leading) {
                    path.move(to: CGPoint(x: rect.minX, y: rect.minY + inset)); path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY - inset))
                }
                if model.stops.contains(.trailing) {
                    path.move(to: CGPoint(x: rect.maxX, y: rect.minY + inset)); path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - inset))
                }
                if model.stops.contains(.top) {
                    path.move(to: CGPoint(x: rect.minX + inset, y: rect.minY)); path.addLine(to: CGPoint(x: rect.maxX - inset, y: rect.minY))
                }
                if model.stops.contains(.bottom) {
                    path.move(to: CGPoint(x: rect.minX + inset, y: rect.maxY)); path.addLine(to: CGPoint(x: rect.maxX - inset, y: rect.maxY))
                }
            }
            .stroke(Color.primaryBlue, style: StrokeStyle(lineWidth: 3, lineCap: .round))
        }
    }
}
