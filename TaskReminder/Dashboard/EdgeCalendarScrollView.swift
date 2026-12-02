import AppKit
import SwiftUI

/// A direction is owned until the physical gesture and its momentum finish.
struct EdgeCalendarSwipe {
    enum Axis { case undecided, horizontal, vertical }
    private(set) var axis = Axis.undecided
    private(set) var x: CGFloat = 0
    private var y: CGFloat = 0
    private(set) var committed = false

    mutating func reset() { self = .init() }
    mutating func finish() { committed = true }

    mutating func update(dx: CGFloat, dy: CGFloat, width: CGFloat) -> Int? {
        guard dx.isFinite, dy.isFinite else { return nil }
        x += dx; y += dy
        if axis == .undecided, max(abs(x), abs(y)) >= 6 {
            axis = abs(x) > abs(y) * 1.2 ? .horizontal : .vertical
        }
        guard axis == .horizontal, !committed, abs(x) >= max(42, min(76, width * 0.22)) else { return nil }
        committed = true
        return x < 0 ? 1 : -1
    }
}

final class EdgeCalendarNativeScrollView: NSScrollView {
    var onPreview: (CGFloat) -> Void = { _ in }
    var onDay: (Int) -> Void = { _ in }
    var onPosition: (CGFloat) -> Void = { _ in }
    var contentHeight: CGFloat = 0
    private var swipe = EdgeCalendarSwipe()
    private var idleWork: DispatchWorkItem?
    private var observer: NSObjectProtocol?
    private var didSetPosition = false
    private(set) var gestureEnabled = true

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        drawsBackground = false
        borderType = .noBorder
        hasVerticalScroller = true
        hasHorizontalScroller = false
        horizontalScrollElasticity = .none
        verticalScrollElasticity = .automatic
        autohidesScrollers = true
        scrollerStyle = .overlay
        contentView.postsBoundsChangedNotifications = true
        observer = NotificationCenter.default.addObserver(forName: NSView.boundsDidChangeNotification,
            object: contentView, queue: .main) { [weak self] _ in
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    self.onPosition(self.contentView.bounds.minY)
                }
            }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    deinit { idleWork?.cancel(); if let observer { NotificationCenter.default.removeObserver(observer) } }

    override func layout() {
        super.layout()
        documentView?.frame.size = NSSize(width: contentSize.width, height: contentHeight)
    }

    func setPosition(_ position: CGFloat, reset: Bool) {
        guard !didSetPosition || reset else { return }
        didSetPosition = true
        contentView.scroll(to: NSPoint(x: 0, y: max(0, min(position, contentHeight - contentSize.height))))
        reflectScrolledClipView(contentView)
    }

    func setGestureEnabled(_ enabled: Bool) {
        guard enabled != gestureEnabled else { return }
        gestureEnabled = enabled
        idleWork?.cancel(); swipe.reset()
    }

    override func scrollWheel(with event: NSEvent) {
        guard gestureEnabled, !event.modifierFlags.contains(.control), !event.modifierFlags.contains(.shift) else {
            super.scrollWheel(with: event); return
        }
        idleWork?.cancel()
        if event.phase.contains(.began) { swipe.reset(); onPreview(0) }
        if event.phase.contains(.cancelled) {
            swipe.reset(); onPreview(0); return
        }
        // Momentum inherits the finger gesture's axis and commit, including a short swipe.
        let direction = swipe.update(dx: event.scrollingDeltaX, dy: event.scrollingDeltaY, width: bounds.width)
        if let direction { onDay(direction) }
        if swipe.axis == .horizontal {
            if !swipe.committed { onPreview(max(-bounds.width, min(bounds.width, swipe.x))) }
            if event.phase.contains(.ended) || event.momentumPhase.contains(.ended) { onPreview(0) }
        } else { super.scrollWheel(with: event) }
        if event.phase.contains(.ended) { swipe.finish() }
        // Phase-less wheels use a quiet gap; phased gestures remain locked through momentum.
        if event.phase.isEmpty && event.momentumPhase.isEmpty || event.momentumPhase.contains(.ended) {
            let work = DispatchWorkItem { [weak self] in self?.swipe.reset(); self?.onPreview(0) }
            idleWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.22, execute: work)
        }
    }
}

/// Like the rest of the panel, the first press works while another app is active, so a block can be dragged at once.
final class EdgeCalendarDocumentView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

struct EdgeCalendarTimeScroll<Content: View>: NSViewRepresentable {
    var contentHeight: CGFloat
    var position: CGFloat
    var positionReset: UUID
    var enabled: Bool
    var onPosition: (CGFloat) -> Void
    var onPreview: (CGFloat) -> Void
    var onDay: (Int) -> Void
    /// Hands the native scroll view to code that follows drags.
    var onScrollView: (NSScrollView) -> Void = { _ in }
    @ViewBuilder var content: () -> Content

    final class Coordinator {
        var reset: UUID?
    }
    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> EdgeCalendarNativeScrollView {
        let scroll = EdgeCalendarNativeScrollView()
        let host = EdgeCalendarDocumentView(rootView: content())
        host.sizingOptions = []
        scroll.documentView = host
        return scroll
    }

    func updateNSView(_ scroll: EdgeCalendarNativeScrollView, context: Context) {
        withTransaction(context.transaction) {
            (scroll.documentView as? EdgeCalendarDocumentView<Content>)?.rootView = content()
        }
        scroll.contentHeight = contentHeight
        scroll.onPosition = onPosition
        scroll.onPreview = onPreview
        scroll.onDay = onDay
        onScrollView(scroll)
        scroll.setGestureEnabled(enabled)
        scroll.needsLayout = true
        let reset = context.coordinator.reset != positionReset
        context.coordinator.reset = positionReset
        // SwiftUI state may not be mutated synchronously from updateNSView.
        DispatchQueue.main.async { scroll.layoutSubtreeIfNeeded(); scroll.setPosition(position, reset: reset) }
    }
}
