# Focus plan

Interactive proposal, created November 2026. Open `prototype.html` directly. It uses sample data and no network. **This has not been added to the Mac app.**

It combines the approved Focus Priorities prototype (`taskreminder-focus.html`, November 24, 2026) with reminders that follow the user's plan. It keeps the approved Dashboard layout, opens to This Week, shows next steps, offers one-click carryover and keeps Upcoming Deadlines. Reminder rules, Plan next week, long-term goals in This Week, the Now line, task order, the planned-time total and the repeated Later question are new proposals. It replaces the next-task rules in `../clear-next/`.

## Each part has one job

| Part | Question it answers |
|---|---|
| This Week | What do I want to move forward? |
| Today | What am I choosing to do today? |
| Calendar | When will I do it? This is optional. |
| Availability | When may the app suggest a task from Today that has no set time today? |
| Reminders | How can the app help me follow these choices? |

## Focus

- **Saved data:** Focus saves task IDs in order, by day or by the Monday that starts the week. Titles, steps, progress, deadlines and sessions come from the task or Calendar. Changing Focus, a deadline or a session never changes the other two.
- **Adding tasks:** use Add task, Focus… in the task lists or + in Upcoming Deadlines. All accept tasks and steps. Adding only requires choosing the task.
- **Steps:** This Week shows the next unfinished step. Finishing it shows the following step but never adds that step to Today.
- **Plan next week:** choices are saved under next Monday's date, so they become This Week automatically. This doesn't add a third tab.
- **Long-term goals:** goals chosen in the long-term plan appear in This Week automatically. They can't be removed there, and their data stays separate.
- **Now line:** shows the current timer, a session that's due, the first Today task without a set time today, or free time. It has the only highlighted button in the app window. Reminders are separate windows with their own highlighted button.
- **Order:** the first task in Today is first in line. ↑ moves a task to the top.

## Planning

Focus opens once each day. On a new week, it starts with This Week, then moves to Today. Today shows, in order:

1. Tasks already chosen for today
2. Weekly priorities and their next steps
3. Unfinished tasks and recently missed sessions to carry over
4. Other sessions scheduled for today
5. Late tasks and tasks due by the end of tomorrow that don't have a plan. They can be added to Today, or to Tomorrow when that still meets the deadline. Late tasks can also move to Tomorrow.

Done hides sections 2 and 5. Late and upcoming deadlines stay in Upcoming Deadlines. Planning doesn't open again that day unless the user chooses Plan today.

The total counts each task once, along with focus time already recorded today. It compares this with the user's usual focus time but never blocks a choice. The sample uses three hours. The app should show this only after it has enough history, and the number is only a guide.

## Reminders

- **Planned sessions** appear on time, even if the task isn't in Today, planning is open or another timer is running.
- **Delays the user chose** return when due. During a timer, planned session or planning, they wait.
- **A missed session** asks about a new time once, when no calendar event is in progress. Sessions missed by the next day move to morning planning. Starting a task early counts for its session.
- **Today tasks without a set time today** can be suggested only during Availability, at most once per period. Not now doesn't bring up another task. Any reminder, plan change, new session or finished session also uses up the suggestion for that period.
- **Other tasks never appear as regular reminders.** With Today empty or no Availability, the app suggests nothing. Planned sessions, missed sessions and chosen delays still work.
- This covers regular task reminders. New-task review, Small To-Dos, habits and long-term goal popups need a separate review.

## Later

- Later skips days that would go over the usual focus time. If every available day before the deadline is full, the user must choose a time.
- Later sets or moves a session but doesn't change Focus. The task doesn't return to the Now line before that time.
- The first three Laters work as usual. From the fourth, Later requires a reason. Start for 5 min, Back and Not today don't.
- **Not today** removes the task from Today and keeps it in This Week if it's there. If a session prompted the reminder, only that session is skipped. Other sessions stay. Not today doesn't add to or reset the count.
- A big task and its steps share one count. Five minutes of work in one session, more progress or a finished task or step resets it. Undo restores the count and keeps the reason as a draft.

## Research proposal check

In **Planned day**, the tests remove the sample selections, then:

1. Add the proposal, due January 12, to This Week.
2. Add its first step, which has no deadline, to Today.
3. Start the step and schedule a separate 6 PM session while the timer runs.
4. Finish the step. The proposal keeps its deadline and shows the next step, which isn't added to Today.

Other tests cover carryover, new days and weeks, reopening, removing tasks and keyboard use.

## Decide after trying it

1. Is one suggestion per Availability period right, or should Today tasks never be suggested?
2. Does the planning order help without making the list too long?
3. Should changing the plan use up the period's suggestion? This is quieter, but could leave out a useful one.
4. Should the planned-time total count work already finished today? The prototype does.
5. Should Not today also be available in the first three reminders? Adding it would make those reminders more crowded.

## What this prototype leaves out

- Sample rules replace Apple Reminders, Calendar, sync, app ranking and focus history. Reminder hours, Do Not Disturb, weekend mode and Availability for each list are left out. The app must keep those limits.
- Long-term sessions work like ordinary sessions here. In the app, they keep Snooze until Later can respect weekly goals and Calendar sync.
- Reminder editing comes from `../clear-next/`. Custom Later times, Change, partial sessions, dragging to move or resize a session, Week view, notes and Pomodoro are left out.
- Shuffle is also left out. If it stays, it should choose only from Today.
- Only one timer runs at a time. Starting another task stops the first and keeps its time. The app's support for multiple sessions should stay.
- Time jumps replace real reminder checks. Reopen app saves data in this browser, not in the app.
- `../edge-planning/` proposes scheduling from the sidebar. Check that it follows these rules before combining them.

## Before building it in the Mac app

- Give Focus its own storage. Don't use `todayTaskIDs`: it can come from Calendar blocks, be replaced when a plan is saved, and be cleared on a new day. The achievement for finishing today's plan also needs to use Focus.
- Keep `LongTermWeekCommitment` as the source for weekly long-term goals, and combine its review with planning. Both already use Monday–Sunday weeks.
- Combine the daily Calendar prompt and weekly long-term review into one planning view, rather than adding another prompt.
- Replace the `AGENTS.md` rule to continue automatic reminders in unplanned Availability only after this design is approved. Update the current tests for that rule too.
- Save which suggestion periods have been used, so restarting the app doesn't repeat them. Test overlapping, overnight and per-list Availability, daylight saving time and time zone changes.
- Save Later counts and reasons on this Mac, not in shared Apple Reminders notes. Save each count and its session together, or save neither.
- Remove deleted tasks from Focus. Keep selections through renames, list moves and sync. Test what happens if Apple Reminders changes a task's identifier.
- Undo must not reverse time worked or leave Apple Reminders, achievements and focus history out of step.
- Test the desktop companion, VoiceOver, input methods, multiple displays, full-screen Spaces, sleep and accessibility settings in Xcode.

Build and test in this order: Focus, planning ahead, reminders, then planned time and Later. Focus alone doesn't reduce the current reminders.

## Checks

`PLAYWRIGHT=/path/to/playwright node verify.cjs` covers 34 flows. It also checks every situation and key screen at 1240, 820 and 390 px in light and dark. These checks cover sideways scrolling, text size, contrast and highlighted buttons. The run also checks for script errors and network requests. The task picker is tested only in flows, not in the layout checks. Set `SHOTS=/output/folder` for screenshots.
