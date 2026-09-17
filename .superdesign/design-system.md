# TaskReminder Design System

## Product Context

TaskReminder is a native macOS menu bar productivity app. It uses centered AppKit panels hosting SwiftUI views for urgent reminders, task summaries, daily planning, habit prompts, and compact progress tracking. The Small To-Dos surface is a secondary checklist for quick daily errands. It must feel calm and lightweight while remaining visually related to the app's more urgent task panels.

## Platform And Interaction

- Native macOS desktop interface using SwiftUI and AppKit conventions.
- System SF Pro typography and SF Symbols only.
- Mouse, trackpad, and keyboard interaction must all work.
- Controls use native buttons, text fields, checkboxes, and scroll behavior.
- Light and dark mode are both first-class; use semantic macOS colors instead of fixed light backgrounds.
- Panels are centered, floating, movable, and fully opaque at the content surface.

## Colors

- Window background: macOS `windowBackgroundColor`.
- Card and panel background: macOS `controlBackgroundColor`.
- Borders and dividers: macOS `separatorColor`.
- Primary text: macOS `labelColor`.
- Secondary text: macOS `secondaryLabelColor`.
- Blue action/accent: `#007AFF`.
- Green completion/accent: `#34C759`.
- Red destructive/urgent: `#FF3B30`.
- Orange supporting status: `#FF9500`.
- Yellow supporting status: `#FFCC00`.
- Do not add gradients, decorative blobs, glassmorphism, beige surfaces, purple themes, or custom brand colors.

## Typography

- Use the macOS system font everywhere.
- Window title: 20px bold.
- Section title: 16px semibold.
- Body and row text: 14px regular or medium.
- Secondary labels: 12px regular.
- Do not use custom display fonts, handwritten fonts, negative letter spacing, or viewport-scaled type.

## Spacing And Geometry

- Spacing scale: 4, 8, 12, 16, 24, 32px.
- Window radius: 16px.
- Card radius: 12px.
- Button radius: 8px.
- Input and compact badge radius: 6px.
- Main panel border: 1.5px semantic separator color.
- Internal rows may use a 1px semantic separator border or unframed dividers.
- Main panel shadow: black at 22% opacity, 24px blur, y offset 12px.
- Avoid nested cards and decorative container chrome.

## Buttons And Icons

- Use SF Symbols matching the existing app: `checklist`, `plus`, `checkmark.circle.fill`, `circle`, `trash`, `xmark.circle.fill`.
- Primary command: green or blue filled button with white text.
- Secondary command: blue text on a soft blue semantic surface.
- Destructive action: red trash icon button with a tooltip/accessibility label.
- Icon-only buttons must have an accessibility label and a stable hit target.

## Small To-Dos Requirements

- Header contains a checklist icon, `Small To-Dos`, remaining count, and close icon.
- A quick-add text field accepts Return; a plus icon button performs the same action.
- Incomplete items appear before completed items.
- Each row has a native checkbox, editable title, and delete icon.
- Completed rows remain visible for the day with checked state, secondary text, and strikethrough.
- The surface must have a useful empty state with the add field still available.
- No priority, category, due date, difficulty, duration, progress slider, badges, or celebration controls.
- Automatic and manual presentations use the same compact view.
- Present the Small To-Dos panel at roughly 410x360 in the current screen's top-left corner with a 24px margin; it must not resemble the large centered urgent-task alert.

## Motion

- Window appearance may fade in over 0.3 seconds, matching the existing app.
- Checkbox/list reordering may animate over 0.18 seconds.
- Honor reduced-motion settings and do not use looping animation.
