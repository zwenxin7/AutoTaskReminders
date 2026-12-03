import AppKit
import SwiftUI

/// Moves the desktop companion when its pill is dragged.
protocol PillDragHandling: AnyObject {
    func pillDragBegan(in panel: NSWindow)
    func pillDragMoved()
    func pillDragEnded()
}

final class InteractivePanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    /// A press this close to the window's bottom is on the pill. Once it moves
    /// `MiniProgressLayout.pillDragThreshold` points, it drags the pill instead of reaching a control.
    var pillDragBandHeight: CGFloat = 0
    weak var pillDragHandler: PillDragHandling?
    private var pillPress: NSPoint?
    private var isDraggingPill = false

    override func sendEvent(_ event: NSEvent) {
        guard let handler = pillDragHandler else { return super.sendEvent(event) }
        switch event.type {
        case .leftMouseDown:
            isDraggingPill = false
            pillPress = event.locationInWindow.y <= pillDragBandHeight ? NSEvent.mouseLocation : nil
        case .leftMouseDragged:
            if isDraggingPill {
                handler.pillDragMoved()
                return
            }
            if let press = pillPress, MiniProgressLayout.isPillDrag(from: press, to: NSEvent.mouseLocation) {
                isDraggingPill = true
                // To the control under the pointer this looks like leaving it, so releasing never clicks it.
                sendAway(.leftMouseDragged, like: event)
                handler.pillDragBegan(in: self)
                handler.pillDragMoved()
                return
            }
        case .leftMouseUp:
            pillPress = nil
            if isDraggingPill {
                isDraggingPill = false
                sendAway(.leftMouseUp, like: event)
                handler.pillDragEnded()
                return
            }
        default:
            break
        }
        super.sendEvent(event)
    }

    private func sendAway(_ type: NSEvent.EventType, like event: NSEvent) {
        guard let away = NSEvent.mouseEvent(
            with: type, location: NSPoint(x: -10_000, y: -10_000), modifierFlags: event.modifierFlags,
            timestamp: event.timestamp, windowNumber: windowNumber, context: nil,
            eventNumber: event.eventNumber, clickCount: event.clickCount,
            pressure: type == .leftMouseUp ? 0 : event.pressure
        ) else { return }
        super.sendEvent(away)
    }
}

enum TextInputIdentifier: String, CaseIterable {
    case calendarNewItem = "text-input.calendar-new-item"
    case ideaAdd = "text-input.idea-add"
    case habitName = "text-input.habit-name"
    case miniProgressNote = "text-input.mini-progress-note"
    case newTaskTitle = "text-input.new-task-title"
    case quickTodoAdd = "text-input.quick-todo-add"
    case quickTodoTitle = "text-input.quick-todo-title"
    case reminderDaysBeforeDeadline = "text-input.reminder-days-before-deadline"
}

struct WindowFocusActivator: NSViewRepresentable {
    let onWindowReady: (NSWindow) -> Void

    func makeNSView(context: Context) -> WindowFocusView {
        let view = WindowFocusView()
        view.onWindowReady = onWindowReady
        return view
    }

    func updateNSView(_ nsView: WindowFocusView, context: Context) {
        nsView.onWindowReady = onWindowReady
    }
}

final class WindowFocusView: NSView {
    var onWindowReady: ((NSWindow) -> Void)?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let window else { return }
        DispatchQueue.main.async { [weak self, weak window] in
            guard let self, let window else { return }
            self.onWindowReady?(window)
        }
    }
}
