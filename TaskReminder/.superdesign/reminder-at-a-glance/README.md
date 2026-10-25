# Reminder: at a glance

Local interaction prototype, October 25, 2026. Open `prototype.html` directly or serve this directory. All actions use sample data and never call the app. Superdesign preflight was unavailable because `npx` was absent; no cloud draft was created.

## Layout proposal

- 620 pt baseline width, 540 pt minimum preview width; height follows visible content with no reserved blank body or empty feedback row. The ordinary short-title popup targets about 320 pt high, expanding only for actual notes, wrapped titles, planned times or messages. Keep system typography and the existing list accent.
- Task title and deadline status lead; planned work time is separate from the task deadline. Typography uses a 20 pt semibold title, 18 pt progress, 13 pt controls/values, 12 pt field labels and summaries, 11 pt secondary metadata/axes and 10 pt map captions. Dates and durations share a 60 pt label column. Footer actions keep 13 pt type at narrow widths rather than shrinking labels.
- Left: editable deadline, duration and difficulty on one row, progress, latest populated note.
- Right: existing compact priority map, short semantic summary (without repeating classification explanations), task type and reminder tier. Classification instructions stay in classification.
- One footer: Shuffle, Snooze with adjacent duration, conditional Replan, Save progress/Complete, Start. Start is the single emphasized default action.
- Step variant keeps parent context, completed count and current step visible. Start and completion target the step. Full history and arbitrary step lists open on demand; empty notes have no placeholder.
- No scrolling for ordinary fields, populated example notes, planned times or inline errors. Long titles wrap. Unbounded text/list content needs a separate readable detail surface rather than silent clipping.
- Hover alone never edits. Wheel and precise input adjust durations; the compact map supports pointer and arrow keys. Deadline date and time are separate inline hover-scroll fields: one day or one minute per scroll step. Click/focus for precise YYYY-MM-DD or HH:mm input, Enter to commit, Escape to cancel. Empty time means All day. Hover/focus alone never enables a time; the first intentional time scroll enables 18:00. Date edits preserve an existing time; time wraps without moving the date. No calendar dialog is required.

## Source inventory for the approved implementation

| Path | Current behavior | Proposed treatment |
| --- | --- | --- |
| `Popup/TaskAlertView.swift` | Standalone and planned tasks share a scrolling classification layout | Replace with compact two-column reminder layout; reuse `PriorityMapView(.compact)` and existing hover controls. Preserve save-failure handling and planned-block validation. |
| `Popup/StepTaskAlertView.swift` | Separate compact view, but its default content is wrapped in a ScrollView | Keep current-step summary and actions visible; move unbounded full checklist/history to on-demand detail. Include planned-step combination. |
| `Popup/AlertWindowController.swift` | Regular task uses 70% screen width × 58% height; steps use 580 × 320 | Coordinate content-based bounds with both task branches and supported display sizes, including branch changes after Shuffle. |
| `Components/PriorityMapView.swift` | Shared classification and compact presentations already exist | Reuse compact presentation; retain accessible adjustment and committed deadlines. |
| `Components/HoverWheelPicker.swift`, `Popup/DueDateEditor.swift` | Shared value adjustment and date behavior | Reuse existing business logic and precise editors; no new picker dependency. |
| `Popup/HabitAlertView.swift` | Existing 520-wide non-scrolling habit reminder | Already fits this behavior; retain unless native visual checks show overflow. |

`TaskFormView` is new-task classification; `SummaryPopupView` is a multi-item report. Neither is a routine single-task reminder, so their legitimate long content is outside this redesign.

## Validation and remaining work

`verify.cjs` checks standalone, planned, step and planned-step scenes, short/long-title populated states, three viewport widths, hover/wheel/precise values, bounds, progress, keyboard priority, deadline editing, snooze error and step selection. Screenshots are temporary artifacts in `/tmp` rather than project backups.

Native SwiftUI implementation is pending visual-direction approval. Prototype layout checks do not validate AppKit fitting, actual business rules, long localized strings, VoiceOver, display scaling or Xcode behavior. Verify those during source implementation and user Xcode acceptance. No production Swift code or installed app changed in this design task.
