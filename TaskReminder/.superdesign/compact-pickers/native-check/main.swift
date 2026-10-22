// Isolated source-level UI check. Uses fictional values and no TaskReminder stores.
import AppKit
import SwiftUI

extension Color {
    static let textSecondary = Color(nsColor: .secondaryLabelColor)
    static let textPrimary = Color(nsColor: .labelColor)
    static let cardBackground = Color(nsColor: .controlBackgroundColor)
    static let borderColor = Color(nsColor: .separatorColor)
    static let primaryRed = Color.red
}
var minutes = 25
var count = 2
var time = 570
var date = Calendar.current.date(from: DateComponents(year: 2026, month: 10, day: 19))!
let root = VStack(alignment: .leading, spacing: 22) {
    HStack { Text("Duration"); CompactHoverDurationWheel(totalMinutes: Binding(get: { minutes }, set: { minutes = $0 }), minimumMinutes: 1, maximumMinutes: 180, compactWidth: 80, labelStyle: .duration, accessibilityLabel: "Work duration") }
    HStack { Text("Time"); CompactHoverTimeWheel(minutesSinceMidnight: Binding(get: { time }, set: { time = $0 }), accessibilityLabel: "Start time") }
    HStack { Text("Date"); CompactHoverDateWheel(date: Binding(get: { date }, set: { date = $0 }), accessibilityLabel: "Due date") }
    HStack { Text("Count"); CompactHoverWheelPicker(selection: Binding(get: { count }, set: { count = $0 }), options: (1...99).map { HoverWheelOption(value: $0, title: "\($0) ×") }, compactWidth: 86, accessibilityLabel: "Cycles") }
}.padding(20).frame(width: 340, height: 260)
let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let window = NSWindow(contentRect: NSRect(x: 0,y: 0,width: 340,height: 260), styleMask: [.titled], backing: .buffered, defer: false)
window.isReleasedWhenClosed = false
let host = NSHostingView(rootView: root)
window.contentView = host
window.orderFrontRegardless()
func tick(_ seconds: Double = 0.08) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)); host.layoutSubtreeIfNeeded() }
func descendants(_ root: NSView) -> [NSView] { [root] + root.subviews.flatMap(descendants) }
func captures() -> [NSView] { descendants(host).filter { String(describing: type(of: $0)).contains("ContinuousScrollWheelCaptureNSView") } }
func key(_ code: UInt16, characters: String = "", view: NSView) {
    let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)!
    view.keyDown(with: event)
    tick()
}
func click(_ view: NSView) {
    let point = view.convert(NSPoint(x: view.bounds.midX,y: view.bounds.midY), to: nil)
    for kind in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
        let event = NSEvent.mouseEvent(with: kind, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
        if kind == .leftMouseDown { view.mouseDown(with: event) } else { view.mouseUp(with: event) }
    }
    tick()
}
tick()
precondition(captures().count == 4, "Every shared picker must host its event capture")
let original = minutes
key(126, view: captures()[0])
precondition(minutes == original + 1, "Collapsed keyboard adjustment must update binding")
click(captures()[0])
let fields = descendants(host).compactMap { $0 as? NSTextField }.filter { $0.isEditable }
precondition(!fields.isEmpty, "Click must reveal an inline precise editor")
let field = fields[0]
window.makeFirstResponder(field)
tick()
if let editor = field.currentEditor() as? NSTextView {
    editor.selectAll(nil)
    editor.insertText("35", replacementRange: editor.selectedRange())
    key(36, characters: "\r", view: editor)
} else { fatalError("Exact value must accept keyboard focus") }
precondition(minutes == 35, "Return must commit the precise value")
precondition(captures().count == 4, "Exact commit must restore the compact field")
// Scroll opens the wheel. Drag uses window coordinates and keeps bindings unchanged until release.
let scroll = NSEvent(cgEvent: CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: -1, wheel2: 0, wheel3: 0)!)!
captures()[0].scrollWheel(with: scroll)
tick(0.2)
precondition(captures().count == 6, "Duration hover overlay must contain two columns")
let columns = captures().filter { $0.bounds.width == 34 }
precondition(columns.count == 2, "Duration columns must be compact")
let minuteColumn = columns[1]
let dragPoint = minuteColumn.convert(NSPoint(x: minuteColumn.bounds.midX, y: minuteColumn.bounds.midY), to: nil)
func mouse(_ kind: NSEvent.EventType, y: CGFloat, view: NSView) {
    let event = NSEvent.mouseEvent(with: kind, location: NSPoint(x: dragPoint.x, y: y), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, eventNumber: 2, clickCount: 1, pressure: 1)!
    if kind == .leftMouseDown { view.mouseDown(with: event) }
    else if kind == .leftMouseDragged { view.mouseDragged(with: event) }
    else { view.mouseUp(with: event) }
    tick(0.02)
}
let beforeDrag = minutes
mouse(.leftMouseDown, y: dragPoint.y, view: minuteColumn)
mouse(.leftMouseDragged, y: dragPoint.y + 53, view: minuteColumn)
precondition(minutes == beforeDrag, "Drag preview must not write the value")
mouse(.leftMouseUp, y: dragPoint.y + 53, view: minuteColumn)
precondition(minutes == beforeDrag + 2, "Drag must snap on release")
mouse(.leftMouseDown, y: dragPoint.y, view: minuteColumn)
mouse(.leftMouseDragged, y: dragPoint.y + 40, view: minuteColumn)
let beforeCancel = minutes
key(53, characters: "\u{1b}", view: minuteColumn)
tick(0.2)
precondition(minutes == beforeCancel, "Cancelled drag must retain the saved value")
precondition(captures().count == 4, "Escape must dismiss the overlay")
mouse(.leftMouseUp, y: dragPoint.y + 40, view: minuteColumn)
precondition(captures().count == 4, "Release after cancellation must not open an exact editor")
captures()[0].scrollWheel(with: scroll)
tick(0.2)
window.close()
print("PASS: all four native controls mount; keyboard changes binding; click enables precise input; Return commits and restores compact mode; drag previews without saving, release snaps, Escape cancels and dismisses.")
