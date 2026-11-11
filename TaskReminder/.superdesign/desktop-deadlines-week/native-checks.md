# Native edge Deadlines — Xcode validation

The native implementation is in `Dashboard/EdgeDeadlineRules.swift`, `EdgeDeadlinesView.swift` and `EdgeDeadlinesWindowController.swift`. `App/TaskReminderApp.swift` starts/stops its controller and forwards Space changes. SwiftPM discovers the new Swift files automatically.

The panel observes the same `ReminderSyncEngine.planningTasks`, `ListThemeStore` and `AppHealthState` as the existing app. Start resolves the latest task by ID and calls `TaskScheduler.startTask`, which owns the existing focus popup, sessions and timer. The panel owns only presentation state. Dashboard, Calendar, menu-bar actions, sync callbacks and installed application state were not replaced.

The seven-day window is today through six calendar days later, including timed deadlines earlier today. Older overdue and undated tasks remain accessible through the existing app. All-day tasks do not invent a due time. Completed tasks leave the list. Parent/step rows follow the existing planning snapshot; rows are deduplicated by task ID.

## Source checks

- 13 new tests pass: date boundaries/DST, dense snapshots and saved changes, fill bounds, equal-height/target-screen geometry, fresh-ID action lookup, deleted/completed/loading/sleep safeguards, failure feedback, native light/dark layout at 248/320 pt, and passive per-display handle windows hiding during sleep and staying hidden after queued Space recovery is stopped.
- Native layout fixtures were rendered offscreen with fictional tasks; the narrow light/dark renders were visually inspected. They confirm shared grid edges, 0/50/100% fills, three-row overview, empty-day space and long-title truncation. They are not evidence of real Reminders or full-screen interaction.
- The first full run executed 392 tests with two existing skips and two failures. Both failures were existing foreground-app preconditions: `MiniProgressPresentationTests.testOpeningTimerAndTaskSelectorPreservesForegroundApplication` and `TaskReminderLogicTests.testQuickTodosDoNotActivateApplicationOnShowOrRaise`. The test process itself was already frontmost at the precondition, before their presentation assertions.
- After the additional native layout/window tests and final fixes, a full run excluding those two environment-dependent methods executed 392 tests: 390 passed, two existing tests skipped, zero failures. The two foreground-app cases remain explicitly unverified here; they were not changed or silently converted to skips.
- No packaging, signing, installed-app replacement or real-task mutation was performed to validate this change.

## Run from Xcode

1. Open the existing TaskReminder Swift package and run its macOS target from source. After startup reaches running state, check a left-center handle on every attached display. No browser prototype server is involved.
2. Hover a handle: the shared drawer should reveal without raising Dashboard or interrupting typing in another app. Leave it to collapse. Click the handle to use its keyboard controls; Escape closes the drawer.
3. Verify seven equal collapsed day cells, three rows per populated day and blank space under short/empty days. Hover a crowded day for 0.5 s to expand. Leave the day to collapse after the 0.12 s boundary buffer with a 0.26 s height animation (expansion uses 0.34 s). Check fast entry/exit, scrolling, and keyboard date activation. Reduced Motion should avoid animation.
4. Change a real task's progress/deadline through existing app controls or Reminders. After its normal save/sync, confirm matching data in Dashboard and the edge grid. Check completion, deletion, offline/pending/error and reconnect states. An earlier-today timed task should remain in today's cell.
5. Start a task from the edge row. The existing focus popup should open; repeat the action for an existing session and verify it reuses that session. Pause/end/save in the existing popup. Confirm progress and completion return through existing sync. No second timer should appear in the edge drawer.
6. Check ordinary Spaces, another application's full-screen Space and Split View while typing in that application. Repeat on each physical monitor, including a monitor with a negative/vertical coordinate origin if available. Move between handles, disconnect an active display, and verify the single drawer remains reachable and correctly positioned.
7. Lock/unlock and sleep/wake with a timer running. Handles should hide while unavailable and recover afterward. The drawer must not reopen by itself, and timer/draft ownership must stay in the existing popup system. Also check the separate floating bell remains functional.

Real Spaces/full-screen ordering, physical multi-display behavior, live synchronization and end-to-end pointer/focus behavior remain Xcode acceptance checks. Source tests and offscreen renders do not complete those checks. Package/install only after an explicit command.

## Native appearance refinement

The selected visual direction uses `.ultraThinMaterial` with a solid system-surface fallback for Reduce Transparency, 0.5 pt separators, regular task-title weight, lighter date numerals and restrained light/dark list-color fills. Existing geometry and interaction behavior are retained. The 13 edge-deadline regression tests pass after this refinement; 248/320 pt light/dark calendar fixtures were rendered and visually inspected again. Actual material blending over other applications and nested native hover feedback remain Xcode checks. The two prior foreground-app precondition limitations above were not retested by this focused appearance run.

Detail pass: today’s accent is confined to the date gutter; empty days retain equal blank space and accessible date/empty context, and a 44 pt time column aligns deadline values beside Start. Task titles are 11.5 pt. A faint inner-edge highlight sharpens the material boundary; collapse is 0.26 s versus 0.34 s expansion. The focused 13-test suite passed again and narrow light/dark fixtures were inspected. Verify real material, pointer exit/re-entry during animation, and localized time readability in Xcode.

The collapsed entry now uses a calendar glyph and blue grip on a 20 × 68 pt material tab, within a 22 × 88 pt passive window. Native light/dark tab fixtures were rendered; all 13 focused tests pass. In Xcode, check visibility over a white page, dark editor and wallpaper; hover entry/exit, keyboard activation and the narrow target next to another app’s sidebar. Verify system Reduce Transparency / Reduce Motion and that typing in the foreground app remains uninterrupted. No idle animation or new attention timer was added.
