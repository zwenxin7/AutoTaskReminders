# Edit on the Sidebar Calendar

Interactive prototype, created December 1, 2026. Open `prototype.html` directly. It uses sample data and no network. **On December 1, 2026, the user asked for this to be built. It's now in the Mac app**; see [In the Mac app](#in-the-mac-app). The questions below are still open.

It adds editing to `../calendar-done/`, which the user said works. Finished tasks follow the rules in that README, except where noted under [Changes to finished tasks](#changes-to-finished-tasks).

## Goal

Change a task's planned time in the sidebar as in the main Calendar, without opening it.

## How editing works

| To do this | Do this |
|---|---|
| Move a session | Drag the block. |
| Change its length | Drag its top or bottom edge. |
| Move it to another day | Drag it onto ‹ or › and hold for half a second. Keep holding to go further. Drop it there to keep the time, or on the timeline to choose one. |
| Set exact times | Click the block. Scroll over Date, Start or Length, or use − and +, then click Save. |
| Move a missed session in one click | Click the block, then Move to and its next free time, such as **Move to 3:00 PM**. |
| Remove a session | Click the block, then Remove from plan. The task and deadline stay. |
| Undo | Click Undo at the bottom or press ⌘Z. Press ⇧⌘Z to redo. |

- **While dragging:** the block shows its new time and the first conflict if there's room, such as `Overlaps Ethics seminar`. An outline marks the old time, and other blocks stay still. Hold near the top or bottom to scroll. Escape cancels, even after changing the day.
- **Drags save when dropped. Changes in details wait for Save.** Details preview the change on the timeline and follow the chosen date. Cancel, × and Escape discard it. Until then, clicks elsewhere in the sidebar don't do anything, so they can't lose the change.
- **After its deadline:** a warning appears in details or after a drop. It doesn't stop the change, and the deadline never moves.
- **Missed sessions** say Needs replan. They can move to a new time, but can't be started or resized.

## One-click move for missed sessions

The user asked for this on December 1, 2026, after asking how to move a task skipped in the morning to the afternoon.

- The button uses the same free-time rules as Deadlines and Later (`SmartLaterRules`): at least 30 minutes from now, with 5 minutes around events, other sessions and a running task's expected finish. It stays within reminder hours (8 AM to 10 PM here) and before an upcoming deadline. At 2:20 PM, the first possible time is 3:00.
- It always moves the original session, however long ago it was missed, so no copy is left behind. The deadline stays, and Undo restores the old time and length.
- It names the day if it isn't today. The move opens that day, scrolls to the session and gives it keyboard focus.
- It looks for time for the whole session first, even if that's on another day. If none fits, the button offers less time and shows the length, such as **Move to 9:00 PM · 1h**. As with Later, the session becomes that long.
- With no free time, it says so. You can still drag the session or change its time.
- The button is hidden during an edit, and the − and + buttons don't move. Long-term sessions don't have it, because Later can't move them yet.

## Same rules as the main Calendar

- Times snap to 15 minutes. Task sessions are 15 minutes to 4 hours. Long-term sessions are at least 25 minutes and have no 4-hour limit.
- Overlaps are allowed and use the existing columns. Items in a crowded group can be edited from its list, but not dragged.
- Sessions stay within one day and can't move into the past. The main Calendar shows an error after the drop. Here, the block stops at the next quarter hour. If there's no room left that day, it goes back and says why.
- A current session keeps its start when its length changes, and it can't end in the past.
- Each edit changes only that session. Work in progress, finished tasks, events and deadlines can't be dragged.
- Undo won't change a session that has started, finished or changed since the edit.

## Differences from the main Calendar

- One click opens the details with the editing controls. There's no separate editor or right-click menu.
- The arrows replace dragging sideways across the week.
- It doesn't add sessions. Deadlines already plans a task in one click. Events and Availability are still edited in the main Calendar.

## Changes to finished tasks

- Starting a session early keeps its planned length. Before, the outline continued to the original planned end.
- Pressing Start in the demo's timer uses a planned session only if it's happening now. Starting from a block always uses that block.
- Scrolling up or down now changes a time in the same direction as `HoverWheelPicker`.
- Times that end at midnight show both AM and PM, such as `10:30 PM – 12:00 AM`.

## Before building it in the Mac app

- Save task edits through `DailyPlanManager.editCalendarBlock` and long-term edits through the main Calendar's `changeAnchor` logic. Share the code that both calendars need, and don't add another scheduler. Reuse `CalendarGridRules.moved` and `resized`, and call `TaskScheduler.evaluateNow()` after each change. Check the past-time limit again when saving, because time passes during a drag.
- For the one-click move, reuse `SmartLaterCoordinator`: make the request with the clicked session as `moving`, instead of using `missedSession(for:)`, which finds only sessions the app would still ask about. Include the parent task's deadline. Use `EdgePlanningModel`'s calendar state and its check before saving. Show when the calendar is loading or unavailable, and never treat missing data as free. If the time shown is no longer free, save nothing, say so and show the new time.
- `CalendarBlockInteraction` can't be used as is. It doesn't show snapped times, change days, scroll near edges or keep other blocks still.
- **Keep the panel open during drags and unsaved changes**, even if the pointer leaves. If it closes because of sleep or a Space change, cancel the drag. Decide whether to keep unsaved details.
- Keep dragging separate from vertical scrolling and two-finger day swipes, and don't let a swipe start during a drag. Keep the dragged block in place when the three day pages change, or the drag will end. Stop all timers when the drag ends or the panel closes.
- Share one Undo with Deadlines and Ideas. `EdgePlanningModel` currently keeps only the last change, and `panelDidClose()` clears it. Decide how it should work with ⌘Z and redo without undoing a different change. ⌘Z needs keyboard focus. Clicking Calendar already gives it focus, but dragging shouldn't interrupt typing in another app.
- If the session changes on another device during a drag or edit, save nothing and say so. Show save errors and keep the original time. Keep the main Calendar, iPhone and Apple Calendar copies in sync.
- Long-term sessions can move in Calendar. Deadlines still can't move them. Check that moving one keeps its weekly goals and Calendar sync correct.
- Use `CompactHoverDateWheel`, `CompactHoverTimeWheel` and `CompactHoverWheelPicker`, including their exact-entry options. Offer Edit time to VoiceOver, support Full Keyboard Access, and test Reduce Motion, clock changes, sessions off the 15-minute grid, right-to-left layouts and multiple displays.
- Update the sidebar Calendar rules in `AGENTS.md` after approval.

## In the Mac app

- **Work times** are saved by `Engine/WorkHistoryStore.swift` whenever a task's timer starts, pauses, takes a Pomodoro break or ends. A quit keeps only the time last seen. Finished times come from Reminders, so tasks finished on another device show a finish too. Work from before this was built wasn't saved, so older tasks show only when they were finished.
- **Display** rules are in `Dashboard/EdgeCalendarRules.swift`; the view is `Dashboard/EdgeCalendarView.swift`.
- **Editing** limits and the drag are in `Dashboard/EdgeCalendarEditing.swift`. Drags are followed at the window level, so they survive changing days. Edits are saved through `EdgePlanningModel`, so they share the panel's Undo (also ⌘Z in Calendar). Long-term sessions use the same save as the main Calendar, now shared in `Engine/LongTermAnchorEdits.swift`.
- **One-click move** uses `SmartLaterCoordinator` with the clicked session, checks the calendar again before saving, and offers Change, as Deadlines does.
- **Differences from the prototype:** there's no redo, because the panel's Undo has none. Remove from plan isn't offered for long-term sessions. The timeline also accepts the first click while another app is active, like the rest of the panel.
- **Tests:** `Tests/EdgeCalendarWorkTests.swift` and `Tests/EdgeCalendarEditJourneyTests.swift`, including a real drag that changes day by holding on the arrow.

## Decide after trying it

1. Is half a second the right hold time before the day changes?
2. Should the sidebar Calendar also add sessions? It would need a way to choose a task.
3. Should recorded times on finished tasks be editable, for example after forgetting to stop the timer? Only a missing start time can be added now.

## What this prototype leaves out

It covers Monday, November 30, to Sunday, December 6 (the app searches the next 7 days for free time), with one timer and all-day deadlines only. It doesn't save between visits. It also leaves out syncing, save errors, clock changes, two-finger day swipes, and opening or closing the sidebar. Dragging was tested only with a mouse.

## Checks

`PLAYWRIGHT=/path/to/playwright node verify.cjs` runs 43 checks: the 15 from `../calendar-done/`, adjusted for this version, 20 for editing, and 8 for the one-click move. Drag checks move a real pointer with the button held down. They cover moving, resizing, time limits, changing days, scrolling, canceling, conflicts, details, Undo and redo, missed and long-term sessions, and items that can't move. Layout, cut-off text and contrast are checked in seven examples at sidebar widths of 248, 284 and 360 px, in 900 and 390 px windows, in light and dark. Set `SHOTS=/output/folder` for screenshots.

The one-click checks cover its time rules, shorter times, no free time, other days, overdue tasks, a task in progress, Undo, and when the button is hidden. Layout checks include its longest label.

The checks found that times ending at midnight left out PM at the start. Screenshots showed that a dragged block could hide a class underneath. Both are fixed and tested.
