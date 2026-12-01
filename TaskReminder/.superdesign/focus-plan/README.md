# Focus plan

Interactive proposal, created November 2026. Open `prototype.html` directly. It uses sample data and no network.

> **Chosen on November 30, 2026, to build in Dashboard first.** Focus, planning Today and weeks, and the planned-time total are now in the Mac app's source. See [In the Mac app](#in-the-mac-app). Reminder and Later changes have not been built. [Plan from the sidebar](../focus-sidebar/README.md) is on hold.

It combines the approved Focus Priorities prototype (`taskreminder-focus.html`, November 24, 2026) with reminders that follow the user's plan. It keeps the approved Dashboard layout, opens to This Week, shows next steps and keeps Upcoming Deadlines. Carryover is now part of one suggested plan instead of having its own buttons. Reminder rules, Plan next week, long-term goals in This Week, the Now line, task order, the planned-time total and the repeated Later question are new proposals. It replaces the next-task rules in `../clear-next/`.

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
- **Adding tasks:** use Add task, Focus… in the task lists or + in Upcoming Deadlines. All accept tasks and steps. Adding only requires choosing the task. Focus… also offers Tomorrow. While a plan is open, tasks added to that day or week go into its draft.
- **Steps:** This Week shows the next unfinished step. Finishing it shows the following step but never adds that step to Today.
- **Today rows:** each task takes one line at normal Dashboard widths, with its most useful detail and Start. Schedule, move to top and remove replace the details on hover or keyboard focus, so nothing moves. They stay visible on touch screens. Sessions join the same list with a clock icon.
- **Plan next week:** choices are saved under next Monday's date, so they become This Week automatically. This doesn't add a third tab.
- **Long-term goals:** goals chosen in the long-term plan appear in This Week automatically. They can't be removed there, and their data stays separate.
- **Now line:** shows the current timer, a session that's due, the first Today task without a set time today, or free time. It has the only highlighted button in the app window. Reminders are separate windows with their own highlighted button.
- **Order:** the first task in Today is first in line. ↑ moves a task to the top.

## Planning

Focus opens once each day with **one suggested list**. If the suggestions look right, Use this plan is the only click needed.

- **Change the plan:** click anywhere on a row to select or unselect it. Round blue marks mean chosen, and square checkboxes mean done. Nothing is saved until the user confirms.
- **Why each task is there:** a short label replaces the old sections, such as the big task, "Unfinished yesterday" or "2 days late". A task with several reasons appears once. Being late or due soon comes first, except for tasks already in Today.
- **What is selected first:** tasks already in Today, tasks due today and at least one weekly priority without a session this week. These stay selected even if they go over the usual focus time.
- **What else is selected:** other weekly priorities without a session this week, carryover, late tasks and tasks due tomorrow, in that order, if they fit. Today's sessions always count toward the total.
- **What is hidden:** other unselected suggestions are under "1 more". Late tasks and tasks due by the end of tomorrow always stay visible. Tasks with another session this week aren't selected unless they're due today. A task chosen under "more" stays visible when that list closes.
- **Unselected tasks:** they aren't deleted or finished. Late or due-soon tasks appear again in the next plan if they still need one. Carryover isn't offered again for that period. Leave and Tomorrow buttons are no longer needed.
- **Use this plan:** replaces unfinished Today choices with the selected tasks and keeps finished ones. Undo reopens the plan with the same choices.
- **Skip:** saves nothing. Unfinished tasks then take one line with Review. During Monday planning, Skip on the week goes to Today.
- **Weeks:** Plan next week and Monday planning use the same list. Current choices and unfinished priorities start selected, and long-term goals can't be changed there. If next week was planned early and nothing is left to decide, Monday goes straight to planning Today. Otherwise it takes two clicks: Next, then Use this plan.
- **Timers:** starting a session while planning keeps the draft. The timer controls stay available, and Use this plan is no longer highlighted.

In the sample, planning each task took at least five clicks before. Accepting the suggestion now takes one. The planning card is about 300 px tall instead of about 665 px.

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

## In the Mac app

The code is in `Models/FocusPlan.swift`, `Engine/FocusStore.swift` and `Dashboard/FocusView.swift`.

- **Reminders haven't changed.** Regular reminders still include tasks outside Today. The reminder and Later sections above need separate approval.
- **Week before day (December 1, 2026):** this replaces the rules above and in the prototype for what each plan lists and what Skip does.
  - **Week:** every unfinished big task is listed, with none under "more". Earlier choices and unfinished priorities start selected. Late tasks come next, then tasks with upcoming deadlines, then the rest. Long lists can also be confirmed at the bottom.
  - **Today:** only This Week's tasks, their steps and its long-term goals are suggested, including for carryover. Tasks already in Today and today's sessions stay. One line counts other unplanned tasks due today or tomorrow. A task due today counts as the weekly priority that starts selected.
  - **Order:** if the week's plan hasn't been confirmed, Plan today and the daily plan open the week first and explain why. An empty week can't lead to Today. Skipping it closes planning for the day, and the next day starts with the week again. Plan today still works after Skip. Weeks planned before this change must be confirmed once.
  - **Change this week:** opens the week from Today's plan, then returns with the same unsaved choices.
  - **Adding directly:** Add task and the Focus button can still add any task to Today outside its plan. While Today's plan is open, Add from This Week offers only the week's tasks and their steps.
- **Daily planning:** the automatic prompt opens Dashboard instead of Calendar. The plan also opens the first time Dashboard is shown after 6 AM, if there's something to choose. Opening Calendar to today still counts as that day's automatic prompt, but Dashboard can still show the plan.
- **Long-term goals:** they're still chosen and scheduled in Calendar. Planning a new week links to Calendar if its goals aren't planned. This replaces that week's separate review prompt, and daily planning goes first.
- **Usual focus time:** this is the middle value from days with recorded focus in the past 28 days, not including today. It appears after five such days. Until then, the app uses three hours only to choose what starts selected, and doesn't show that number.
- **Remaining time:** this is the smaller of the time left by progress and the estimate minus today's focus. Work isn't subtracted twice.
- **Steps:** choosing one step doesn't hide another that's late or due soon. The prototype treated all steps of a task as covered.
- **Schedule:** shows Later's free times in a popover, checks Calendar again and adds a separate session. Undo and Change work as they do for Later. Dragging a row to Calendar also works.
- **Add task:** stays open so several tasks can be added. The Focus button in task lists and Upcoming Deadlines also offers Tomorrow and Next Week.
- **Task details:** open below Focus in the existing editor and stay open when switching views, so unsaved edits aren't lost.
- **Finished steps:** can be reopened. The app can't reopen other finished tasks yet.
- **Achievement:** Today's plan complete uses Today in Focus. If Focus is empty, it still uses today's sessions.
- **Storage:** choices are saved on this Mac only and don't sync to iPhone or other Macs. Choices and carryover decisions are saved together.

`Tests/FocusTests.swift` covers the rules, storage, native controls and layouts at 948 and 1,148 pt in light and dark. The research proposal test doesn't start a timer, because Focus uses the app's existing Start function. Still check these in Xcode with real tasks: the morning prompt, Start and the timer, Schedule, dragging to Calendar, row actions on hover and with the keyboard, the desktop companion, VoiceOver and Chinese input.

## Research proposal check

In **Planned day**, the tests remove the sample selections, then:

1. Add the proposal, due January 12, to This Week.
2. Add its first step, which has no deadline, to Today.
3. Start the step and schedule a separate 6 PM session while the timer runs.
4. Finish the step. The proposal keeps its deadline and shows the next step, which isn't added to Today.

Other tests cover carryover, new days and weeks, reopening, removing tasks and keyboard use.

## Decide after trying it

1. Is one suggestion per Availability period right, or should Today tasks never be suggested?
2. Does the suggestion choose the right tasks? Check which ones you often change.
3. Should changing the plan use up the period's suggestion? This is quieter, but could leave out a useful one.
4. Should unfinished tasks start selected? They do if they fit, which saves clicks but may make it easier to keep carrying them over. Nothing is added without confirmation.
5. Should the planned-time total count work already finished today? The prototype does.
6. Should Not today also be available in the first three reminders? Adding it would make those reminders more crowded.

## What this prototype leaves out

- Sample rules replace Apple Reminders, Calendar, sync, app ranking and focus history. Reminder hours, Do Not Disturb, weekend mode and Availability for each list are left out. The app must keep those limits.
- Long-term sessions work like ordinary sessions here. In the app, they keep Snooze until Later can respect weekly goals and Calendar sync.
- Reminder editing comes from `../clear-next/`. Custom Later times, Change, partial sessions, dragging to move or resize a session, Week view, notes and Pomodoro are left out.
- Shuffle is also left out. If it stays, it should choose only from Today.
- Only one timer runs at a time. Starting another task stops the first and keeps its time. The app's support for multiple sessions should stay.
- Time jumps replace real reminder checks. Reopen app saves data in this browser, not in the app.
- `../edge-planning/` proposes scheduling from the sidebar. Check that it follows these rules before combining them.

## Before building it in the Mac app

- Keep the draft separate from saved Focus choices. Save the confirmed plan and carryover decisions together, or save neither. Update session statuses before building the morning plan, or missed sessions will be left out. If tasks change while the plan is open, update the draft without losing the user's choices.
- Check that VoiceOver distinguishes choosing a task from finishing it. Keep extra row actions available without hover.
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

`PLAYWRIGHT=/path/to/playwright node verify.cjs` covers 44 flows, including saving the suggested plan in one click. It also checks every situation and key screen at 1240, 820 and 390 px in light and dark. These checks cover sideways scrolling, text size, contrast and highlighted buttons. The run also checks for script errors and network requests. The task picker is tested only in flows, not in the layout checks. Set `SHOTS=/output/folder` for screenshots.
