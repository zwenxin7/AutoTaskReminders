# Compact task expansion · 2026-10-19

Scope: shared routine controls in Dashboard home and the Deadlines column, with an explicitly different priority-map presentation requested by the user. This is a local interactive prototype, with fictional values and no app data access. SwiftUI behavior and installed app state were not changed.

## Baseline traced

DashboardTaskRow in Dashboard/DashboardView.swift is instantiated by DashboardTaskListCard and DeadlineColumnView. Its expanded branch currently includes ProgressNotesHistoryView with an empty state, the full classification-oriented PriorityMapView, DueDateEditor with a calendar strip, duration/difficulty, progress, long-term goal controls, reminder-tier information, Start/Save/Complete actions and save instructions.

PriorityMapView's initial question, directional explanations and large plot remain appropriate in TaskFormView and task classification. The normal Dashboard expansion retains a small directly editable map, without reproducing that classification flow. Deadlines retains the accepted concise default layout.

## Proposed everyday expansion

1. Title with the existing expand/collapse affordance and priority symbol. Collapse metadata is a single line: deadline, duration, progress. Do not repeat it above those fields when expanded; omit “Your judgment” and difficulty shorthand.
2. One row for due date, optional due time and duration. No permanent calendar strip. Keep the approved compact hover-wheel style: hover waits 300ms without changing a value, scroll adjusts, click or Enter opens precise native input. Three visible rows, 88px popup height. Place overlays inward.
3. One line for the progress slider and percentage. In Dashboard home, place these routine fields beside a 180 × 84 four-quadrant map with terse quadrant labels and small axis captions. The map is visible by default on expansion and supports pointer and keyboard adjustment. No classification question or explanatory paragraphs accompany it.
4. Only show a note preview when a note exists. Expand older notes on demand without repeating the newest note. The add-note field appears only after the note action.
5. One action row: Start/Pause, Complete/Undo, Add note, More. Use accessible labels and tooltips for icon actions. The prototype makes Complete available in both locations.

Default all-day, one-line-title task expansion measures 180px on the board (including its small map) and the unchanged 135px in the 310px Deadlines column, including the task header. Additional notes, wrapping titles, failures and explicitly opened secondary edits may increase height.

## Occasional editing

More provides Task settings, Long-term goal and Set due time / Make all day. Deadlines also retains Adjust priority on demand. Dashboard home uses its visible map directly; for an existing legacy task, its old High/Medium/Low choice remains available without fabricating an assessment point. These are explicit actions within the same compact task area, without a new large editing window.

- Priority: a small 152 × 86 point editor and a terse current assessment; no classification question, coaching paragraphs or numeric scores. Existing legacy High/Medium/Low tasks retain that choice rather than receiving a fabricated map point; their home map shows “Not mapped” until the user deliberately chooses a point. Keyboard arrows adjust a focused map; dragging previews and commits on release; cancellation restores the saved point.
- Task settings: type and difficulty, without classification copy.
- Long-term goal: target date, weekly sessions and minimum focus, using compact value controls.

## Save and synchronization proposal

Edits commit when an interaction finishes; a brief Saving/Saved status replaces permanent Save Changes controls and instructional text. This is a proposed change from the current save-on-close model, to be implemented only after the design is accepted. In a real implementation preserve normalization, live-update merging, scheduler decisions, explicit plan intent and existing failure recovery.

Both placements render the same mock task object, so edited dates, durations, notes, progress and completion state agree. Committed due-date changes regroup Deadlines; the active wheel stays stable during editing. Failed-save simulation retains the changed draft in both locations and offers Retry. No value is sent to Apple Reminders or persisted outside this page.

## Coverage and rollout

Implement the accepted layout in the shared DashboardTaskRow, covering both homepage list cards and date/list groups in DeadlineColumnView. Review any independent everyday task-detail implementations with the same pattern. Preserve classification guidance where classification is actually occurring. The new persistent standard is recorded in AGENTS.md.

This delivery contains only prototype HTML, screenshots, a browser check and design context. No Swift source changes or Swift tests are required for this design-only request.

## Dashboard map revision

User feedback explicitly retained the four-quadrant graph in Dashboard home and accepted the current Deadlines design. The latter was compared against its saved task-card screenshot and remained pixel-identical. This intended context difference is recorded in AGENTS.md; it is not an incomplete category-wide change.
