# Native edge Deadlines — Xcode validation

The native implementation is in `Dashboard/EdgeDeadlineRules.swift`, `EdgeDeadlinesView.swift` and `EdgeDeadlinesWindowController.swift`. `App/TaskReminderApp.swift` starts/stops its controller and forwards Space changes. SwiftPM discovers the new Swift files automatically.

The panel observes the same `ReminderSyncEngine.planningTasks`, `ListThemeStore` and `AppHealthState` as the existing app. Start resolves the latest task by ID and calls `TaskScheduler.startTask`, which owns the existing focus popup, sessions and timer. The panel owns only presentation state. Dashboard, Calendar, menu-bar actions, sync callbacks and installed application state were not replaced.

The list covers three past days, today and six upcoming days, as described in [Today-centered layout](#today-centered-layout). Undated tasks appear only after they are finished. All-day tasks do not invent a due time. Parent/step rows follow the existing planning snapshot; rows are deduplicated by task ID.

## Source checks

- 13 new tests pass: date boundaries/DST, dense snapshots and saved changes, fill bounds, equal-height/target-screen geometry, fresh-ID action lookup, deleted/completed/loading/sleep safeguards, failure feedback, native light/dark layout at 248/320 pt, and passive per-display handle windows hiding during sleep and staying hidden after queued Space recovery is stopped.
- Native layout fixtures were rendered offscreen with fictional tasks; the narrow light/dark renders were visually inspected. They confirm shared grid edges, 0/50/100% fills, three-row overview, empty-day space and long-title truncation. They are not evidence of real Reminders or full-screen interaction.
- The first full run executed 392 tests with two existing skips and two failures. Both failures were existing foreground-app preconditions: `MiniProgressPresentationTests.testOpeningTimerAndTaskSelectorPreservesForegroundApplication` and `TaskReminderLogicTests.testQuickTodosDoNotActivateApplicationOnShowOrRaise`. The test process itself was already frontmost at the precondition, before their presentation assertions.
- After the additional native layout/window tests and final fixes, a full run excluding those two environment-dependent methods executed 392 tests: 390 passed, two existing tests skipped, zero failures. The two foreground-app cases remain explicitly unverified here; they were not changed or silently converted to skips.
- No packaging, signing, installed-app replacement or real-task mutation was performed to validate this change.

## Run from Xcode

1. Open the existing TaskReminder Swift package and run its macOS target from source. After startup reaches running state, check a left-center handle on every attached display. No browser prototype server is involved.
2. Hover a handle: the shared drawer should reveal without raising Dashboard or interrupting typing in another app. Leave it to collapse. Click the handle to use its keyboard controls; Escape closes the drawer.
3. Verify that Today is centered, the other collapsed days are equal in height, and they show up to three rows with blank space under short/empty days. Hover a crowded day for 0.5 s to expand. Leave the day to collapse after the 0.12 s boundary buffer with a 0.26 s height animation (expansion uses 0.34 s). Check fast entry/exit, scrolling, and keyboard date activation. Reduced Motion should avoid animation.
4. Change a real task's progress/deadline through existing app controls or Reminders. After its normal save/sync, confirm matching data in Dashboard and the edge grid. Check completion, deletion, offline/pending/error and reconnect states. An earlier-today timed task should remain in today's cell.
5. Start a task from the edge row. The existing focus popup should open; repeat the action for an existing session and verify it reuses that session. Pause/end/save in the existing popup. Confirm progress and completion return through existing sync. No second timer should appear in the edge drawer.
6. Check ordinary Spaces, another application's full-screen Space and Split View while typing in that application. Repeat on each physical monitor, including a monitor with a negative/vertical coordinate origin if available. Move between handles, disconnect an active display, and verify the single drawer remains reachable and correctly positioned.
7. Lock/unlock and sleep/wake with a timer running. Handles should hide while unavailable and recover afterward. The drawer must not reopen by itself, and timer/draft ownership must stay in the existing popup system. Also check the separate floating bell remains functional.

Real Spaces/full-screen ordering, physical multi-display behavior, live synchronization and end-to-end pointer/focus behavior remain Xcode acceptance checks. Source tests and offscreen renders do not complete those checks. Package/install only after an explicit command.

## Native appearance refinement

The selected visual direction uses `.ultraThinMaterial` with a solid system-surface fallback for Reduce Transparency, 0.5 pt separators, regular task-title weight, lighter date numerals and restrained light/dark list-color fills. Existing geometry and interaction behavior are retained. The 13 edge-deadline regression tests pass after this refinement; 248/320 pt light/dark calendar fixtures were rendered and visually inspected again. Actual material blending over other applications and nested native hover feedback remain Xcode checks. The two prior foreground-app precondition limitations above were not retested by this focused appearance run.

Detail pass: today’s accent is confined to the date gutter; empty days retain equal blank space and accessible date/empty context, and a 44 pt time column aligns deadline values beside Start. Task titles are 11.5 pt. A faint inner-edge highlight sharpens the material boundary; collapse is 0.26 s versus 0.34 s expansion. The focused 13-test suite passed again and narrow light/dark fixtures were inspected. Verify real material, pointer exit/re-entry during animation, and localized time readability in Xcode.

The collapsed entry now uses a calendar glyph and blue grip on a 20 × 68 pt material tab, within a 22 × 88 pt passive window. Native light/dark tab fixtures were rendered; all 13 focused tests pass. In Xcode, check visibility over a white page, dark editor and wallpaper; hover entry/exit, keyboard activation and the narrow target next to another app’s sidebar. Verify system Reduce Transparency / Reduce Motion and that typing in the foreground app remains uninterrupted. No idle animation or new attention timer was added.

## Today-centered layout

The sections above record earlier checks. This section describes the current Deadlines tab. For planning from its rows, see [Edge panel planning](../edge-planning/README.md#mac-app). Opened days now stay open until the panel closes or you collapse them from the date. This replaces the collapse-on-exit checks above.

- **Finished tasks** appear on the day they were finished, whatever their deadline. The date comes from Apple Reminders, through `ReminderSyncEngine.recentlyCompletedTasks`. It isn't saved separately. Completions waiting to sync stay visible, and reopened tasks disappear right away.
- **Today** shows tasks in Focus for today, then tasks with a session today (including missed sessions), then tasks due today. These picks update when the panel opens or the day changes, so planning doesn't move rows. Tasks due on another day also stay on their due date.
- **Late tasks** that aren't in Today move to Late in the bottom bar at midnight after their due date, in the app's priority order. They stay there until they are finished, picked for today or given a new deadline. Planned time includes daily plan sessions, long-term sessions and planned steps.
- **Upcoming tasks** appear on their due date, up to six days ahead. Timed tasks due earlier today stay in Today's normal list until midnight.
- **Layout:** all seven visible days are equal when Today has few tasks. Today then grows, and the other six shrink to at least 85 pt each. Finished tasks are hidden first. Unfinished tasks in Today are never hidden.
- **Lists:** finished and unfinished tasks both come from every Apple Reminders list. `syncedListIDs` is saved but currently unused.

Check in Xcode:

1. Open the panel on a tall and a short display. Today should be centered, or start at its first task if it doesn't fit. Scroll down for days four to six.
2. Finish a task due today, a late task, a task due later and a task with no deadline. Each should appear once in Today with a checkmark. Check again after midnight.
3. Finish and reopen a task on iPhone. Finish a task that repeats in Apple Reminders and check both the finished task and the next one. Check that reordering finished steps keeps their dates.
4. Plan a late task with Later. Its row should show the new time without changing its deadline. Hover for the full details.
5. Fill Today past its limit. Hover and the date button should show the hidden finished tasks. Check VoiceOver, Reduce Motion and Reduce Transparency.
