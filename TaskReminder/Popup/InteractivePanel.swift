import AppKit
import SwiftUI

final class InteractivePanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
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
