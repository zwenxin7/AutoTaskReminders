# Native calendar plan implementation

Implemented the approved three-column Plan Today design in source. Today is a day calendar with availability, local/external calendar events, all-day context, protected anchors and task-linked time blocks. Upcoming Deadlines and Overdue Tasks supply draggable task cards. Tasks without deadlines remain accessible in the Today column's Unscheduled disclosure.

A task can be placed, moved, resized or edited through a native sheet. The start and duration use 15-minute increments, with a 15–240 minute duration. Placement validates the whole typed availability window, busy events, anchor conflicts, daily boundaries and the daily slot cap. Starting or completed tasks cannot be moved; a running focus session cannot be removed from a confirmed plan.

Plan Today edits stay in a draft until confirmation. Calendar and Plan Today share the confirmed plan store; editing a block from Weekly Calendar saves the shared plan through the same validator. Task deadlines and estimated task durations remain independent of the plan duration. Recent 30 days of local plan blocks are retained in UserDefaults, with timezone and delivery state.

## Reminder behavior

- A confirmed schedule owns automatic short-term reminder selection. Scheduled tasks bypass ordinary priority ranking, so a future task cannot be selected early, and a confirmed empty/finished plan does not fall back to all other tasks.
- Start, snooze and end boundaries have a dedicated timer in addition to regular scheduler ticks. Existing lifecycle readiness, active-hours, DND, classification, blocking-popup and focus-session checks remain in force. A waiting reminder may appear while its block is still open, including after wakeup.
- Delivery is persisted only after the alert window is actually shown. A repeated tick or restart does not repeat the same notification. Explicit snoozes can trigger again inside the slot; snooze past the slot end is rejected. Start uses the planned duration in the focus mini window.
- Task deletion/completion, changed availability/type, calendar conflicts, slot exhaustion and timezone changes reconcile the plan. Invalid pending slots become Needs replan. Changed/expired scheduled popups close, and callbacks verify that the captured slot is still current before starting/updating/snoozing. Completed tasks stay quiet; ended focus sessions can be replanned.
- Scheduled alerts display their planned window, support Replan and suppress Shuffle. Protected long-term anchor delivery keeps its existing coordinator path. Shared calendar occurrence expansion honors recurrence exceptions, all-day and overnight events.

## Changed source files

- `Models/DailyPlanBlock.swift`: new block/plan models, shared calendar occurrence/context and placement rules.
- `Components/DailyPlanCalendar.swift`: new native day calendar, draggable/resizable block UI, drop handling and time/duration editor.
- `Popup/DailyPlanView.swift`: three-column planner and confirmation.
- `Engine/DailyPlanManager.swift`: confirmed plan persistence, reconciliation, delivery and snooze state.
- `Engine/TaskScheduler.swift`: timed plan selection, boundary timers and popup actions.
- `WeeklyCalendar/WeeklyCalendarView.swift`: render/edit shared task blocks and reuse occurrence rules.
- `Engine/LongTermCoordinator.swift`: avoid confirmed task blocks when allocating anchors and share occurrence expansion.
- `Popup/AlertWindowController.swift`: scheduled-alert context/presentation acknowledgement and wider planner window.
- `Popup/TaskAlertView.swift`: planned-window display, Replan, 10-minute snooze and slot-end feedback.
- `Popup/MiniProgressController.swift`: mark ended scheduled focus sessions for replanning.
- `../Tests/DailyCalendarPlanTests.swift`: 8 focused regressions for persistence, confirmation, boundaries, snooze, late wake, conflicts, completion/deletion, active sessions, timezone changes, protected anchors and recurring events.

Existing unrelated working-tree changes were retained. No dependency, package manifest or installed app change.

## Verification and Xcode checks

Full source command: `xcrun swift test --package-path .. --scratch-path /private/tmp/taskreminder-calendar-build`.

261 tests passed with no failures. Output: `/private/tmp/taskreminder-calendar-tests.log`. `git diff --check` passed. The new timezone regression initially detected a stale plan-record replacement bug; plan-day matching now preserves the local calendar day across timezone changes and correctly stops invalid delivery.

Native UI and real wall-clock presentation still need the user's Xcode run:

1. Open Plan Today and check actual availability, busy/all-day events and the protected anchor against Weekly Calendar.
2. Drag a task into a future matching slot, move it and resize the bottom edge; test a conflict, then confirm. Check that the same task and timing appear in Weekly Calendar, including after restart.
3. Verify the alert at the planned time, its focus duration, a short snooze, DND/focus blocking and expiry/replanning. Verify a confirmed empty plan stays quiet.

Source-only workflow: no release build, app bundle, packaging, signing, installation or relaunch was performed. Installed app unchanged.
