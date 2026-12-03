import AppKit
import Foundation
@testable import TaskReminder

@MainActor
struct TextInputTests {
    static func runAll() -> (passed: Int, failed: Int) {
        var passed = 0
        var failed = 0

        func assert(_ condition: Bool, _ name: String) {
            if condition {
                passed += 1
            } else {
                failed += 1
                print("FAIL: \(name)")
            }
        }

        let expectedInputs: Set<TextInputIdentifier> = [
            .calendarNewItem,
            .ideaAdd,
            .habitName,
            .miniProgressNote,
            .newTaskTitle,
            .quickTodoAdd,
            .quickTodoTitle,
            .reminderDaysBeforeDeadline
        ]
        assert(
            Set(TextInputIdentifier.allCases) == expectedInputs,
            "Every app text input should be registered in the keyboard-input test catalog"
        )

        let panel = InteractivePanel(
            contentRect: NSRect(x: 0, y: 0, width: 360, height: 220),
            styleMask: [.titled, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.spacing = 8
        stack.edgeInsets = NSEdgeInsets(top: 12, left: 12, bottom: 12, right: 12)

        var fields: [TextInputIdentifier: NSTextField] = [:]
        for identifier in TextInputIdentifier.allCases {
            let field = NSTextField(string: "")
            field.identifier = NSUserInterfaceItemIdentifier(identifier.rawValue)
            field.isEditable = true
            field.isSelectable = true
            stack.addArrangedSubview(field)
            fields[identifier] = field
        }
        panel.contentView = stack
        WindowPresenter.bringToFront(panel, level: .modalPanel)

        assert(panel.canBecomeKey, "Text input panels should be able to become key windows")

        for identifier in TextInputIdentifier.allCases {
            guard let field = fields[identifier] else {
                assert(false, "\(identifier.rawValue) should have a test field")
                continue
            }
            let sample = identifier == .reminderDaysBeforeDeadline ? "7" : "Typed \(identifier.rawValue)"
            let becameFirstResponder = panel.makeFirstResponder(field)
            field.currentEditor()?.insertText(sample)
            panel.makeFirstResponder(nil)

            assert(becameFirstResponder, "\(identifier.rawValue) should accept keyboard focus")
            assert(field.stringValue == sample, "\(identifier.rawValue) should accept typed text")
        }

        panel.orderOut(nil)
        panel.close()

        print("TextInputTests: \(passed)/\(passed + failed) passed")
        return (passed, failed)
    }
}
