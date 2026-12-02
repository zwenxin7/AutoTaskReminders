# Done on the Calendar

Interactive prototype, created December 1, 2026. Open `prototype.html` directly. It uses sample data and no network. **The user said this prototype works on December 1, 2026, and asked for it to be built. It's now in the Mac app**, as described in `../calendar-edit/README.md`. The questions below are still open. `../calendar-edit/` adds editing.

## Goal

A finished task stays on the sidebar Calendar, from when it was started to when it was done, and shows that it's done. Looking back, the day shows time well spent.

## How it works

| Situation | What Calendar shows |
|---|---|
| Timer started | The block moves from its planned time to the real start. It fills up to now, and the rest of the planned time is outlined. |
| Finished | A darker block from the real start to the finish, with a check and **Done** when there's room. No extra clicks. |
| Break of 15 minutes or less, including a paused timer | One block. Focus leaves out the break. |
| Longer break | A new block. Earlier blocks stay filled, without a check. |
| Finished more than 15 minutes after work stopped | The work stays where it was, and a check marks the finish. |
| Finished without the timer | A check at the finish time, in an outline. It doesn't show a duration. **Add start time** is optional. |
| Session ended before the task is finished | The work stays, without a check. |
| Reopened | The check goes away. The work stays. |

- **One check in the timeline per task, when it was finished.** Classes and other events never get one. A finished task's deadline stays, with a plain check instead of a diamond.
- **The color isn't dimmed, and the title isn't crossed out.** The check and darker fill also work when a class has the same color.
- **Planned times are in the details.** Once a task is finished, its planned blocks no longer appear on the timeline.
- **Short blocks show the times beside the title.** Overlapping blocks use the app's columns, where long times wrap. Very short blocks in columns show times only in the tooltip and details. If columns would be too narrow, one block lists everything, such as `4 tasks done`.
- **The line under the date** shows how many tasks were finished and the recorded focus that day, including focus on unfinished tasks. An added start time changes the block, but never adds focus.

## Why finished tasks disappear now

1. `ReminderSyncEngine.allTasks` contains only unfinished reminders. `DailyPlanManager.reconcileCalendarPlan` deletes sessions for tasks that aren't in it, so sessions marked completed are deleted too.
2. `EdgeCalendarRules.entries` leaves out deadlines of completed tasks.
3. The real start is in `MiniProgressItem.sessions`, but `closeWindow` deletes it. Focus events save when focus was recorded and for how long, not when it started. Pauses and resumes aren't saved as times.

Keeping completed sessions isn't enough: they only have planned times.

## Before building it in the Mac app

- Save each stretch of work separately from plans: task ID, title, list, planned session, start, end and focus. Keep it after the task leaves the unfinished list. Save on start, pause, resume, end, completion and sleep, and recover after a crash without counting time away as work. `elapsedTime` can't replace start and end times.
- Save the planned times before the plan check can remove them. Don't let finished work count as busy time or prompt reminders. Never change the planned session, its Apple Calendar event or the deadline to match the real times.
- Show only one block when work, a planned session and a long-term session cover the same thing.
- Use Apple Reminders' finish time for tasks finished elsewhere. `recentlyCompletedTasks` covers about a week and has no due date, so a finished task's deadline must be saved or fetched.
- Work recorded before this is added can't be rebuilt. Recent tasks can show a finish time only.
- A finished step gets its own block, and its big task stays unfinished. Handle recurring tasks by each completion, not just by ID. Leave out ideas. Handle reopening, deleted tasks, several timers, work past midnight, clock changes, and work recorded on iPhone or Watch.
- Use the same source for focus as Dashboard so totals match. Decide what to save when activity tracking is off, and include the new records when history is cleared.
- Keep the sidebar from taking keyboard focus. Support VoiceOver, Reduce Motion and Reduce Transparency. Use `HoverWheelPicker` for the start time, with an exact-entry option.

## Decide after trying it

1. Is 15 minutes the right break before work splits into two blocks?
2. Should unfinished work stay on Calendar too, as it does here? Without it, work would appear only after the task is finished.
3. Should the main Calendar's Day and Week views match? This prototype covers only the sidebar.

## What this prototype leaves out

It has three sample days, one timer at a time and all-day deadlines only. It doesn't include Pomodoro, steps, long-term sessions, syncing, saving or errors, or editing recorded times. Arrow keys change days, but two-finger swipes don't.

## Checks

`PLAYWRIGHT=/path/to/playwright node verify.cjs` runs 15 checks. They cover every situation above plus overlaps, other days, the comparison with the current app, and returning keyboard focus after closing details. Layout, text position, cut-off times and contrast are checked in five examples at sidebar widths of 248, 284 and 360 px, in 900 and 390 px windows, in light and dark. The run also checks for script errors and network requests. Set `SHOTS=/output/folder` for screenshots.

Screenshots showed four problems the first checks missed: text was centered in blocks, the current-time line crossed the active task's text, work before a long break looked planned, and times beside a class were cut off. All four are fixed and tested.
