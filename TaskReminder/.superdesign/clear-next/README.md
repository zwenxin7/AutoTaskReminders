# One clear next task

Interactive proposal, November 29, 2026. Open `prototype.html` directly. It uses sample data and no network. **This has not been added to the Mac app.**

## Goal

You should be able to tell what to do, and start it, within a few seconds. The reminder and Dashboard always show the same next task. One task stands out, a few come next, and the rest stay available.

## How the next task is chosen

Use the first match:

1. The task you're working on
2. A session planned for now
3. The task shown in an open reminder, including after Shuffle
4. A postponed task that is due back (a demo shortcut; see the last section)
5. The highest-ranked task that isn't planned for later or delayed

Ranking copies `TaskRanker` for tasks on the priority map: reminder tier, then importance × 60 + urgency × 40. Edits affect ranking only after they are saved.

**Reminder hours decide when to interrupt. They never hide the next task on the Dashboard.** Planned reminders and tasks due back can still appear, as in the app. The sample gives every list the same reminder times.

## Proposed changes

- **Reminder:** shows the task, deadline, duration, progress, Later and Start. Edit opens the other values in place. The circle marks a task or step done. Priority appears as "Important" only when the deadline doesn't already make the task stand out.
- **Dashboard:** shows Now, up to three Next tasks and Later today when something is planned. All tasks shows everything else, grouped by list or deadline, and always includes the late count. Availability stays in Calendar, and the weekly focus total stays in Achievements.
- **Deadlines column:** removed from the Dashboard because it repeats tasks. Grouping by deadline and the edge panel replace it, but custom date ranges would be available only in Calendar.
- **Task rows:** every row has a circle, list color, title, deadline and Start. Click the title to edit.
- **Edits:** stay as drafts until Save. Start, Later and Done also save them. Cancel discards them. Opening another task keeps the draft, and its row says "Unsaved".
- **After a session:** Stop asks how much is done, so the reminder doesn't need a progress control. Done skips that question.
- **Undo:** works for Later, delays and Done. It keeps saved edits. Undoing Done during a session brings back the timer, paused.
- **Reminder status:** quiet hours show when reminders resume. If no Availability is set, the Dashboard explains that regular reminders won't appear. **The current app shows no regular reminders in this case** because `AvailabilityRules.eligibleTaskTypeIDs` returns no lists, and only says "No Availability blocks today."

## Decide after trying it

1. Should late tasks always come before tasks due soon? The app's ranking can put an important task due tomorrow above a less important late one. The edge panel always puts late tasks first in Today. Try **Falling behind**.
2. Can custom deadline ranges move out of the Dashboard?
3. Is it fine to edit a reminder only after clicking Edit? This would change the at-a-glance rule in `AGENTS.md`, which keeps editable values and progress visible. The Dashboard would also show weekly focus only in Achievements, and the list board would become a list. Update those rules only if this design is approved.
4. Should regular reminders work without Availability? Explaining the problem is the smaller change. Treating no Availability as any time would remove a setup step.

## What this prototype leaves out

- **The current app is a simplified recreation.** Start, Later, Shuffle and opening task rows work. Its other fields are only for display, and its priority labels and card layout are approximate. The timer uses the redesign in both versions.
- Shuffle follows the ranking here. The app picks at random.
- Later uses fixed gaps. It leaves out Change, custom times, partial sessions, missed sessions and calendar checks. See `../smart-later/`.
- Scrolling or arrow keys change values. Removing a deadline, typing exact values, notes, new tasks, Small To-Dos, long-term goals, adding or reordering steps, dragging and Pomodoro are left out. The app would need to keep them.
- The edge panel is left out because `../edge-planning/` also proposes changes to it. Settle both designs before changing its rows.

## Before building it in the Mac app

- Put the choice in one place that both the scheduler and Dashboard use. Keep checks such as intervals, reminder hours, Availability and open windows separate. With different reminder times for each list, decide whether Availability also affects which task is chosen. If it doesn't, the reminder could differ from the Dashboard's task.
- Decide what Dashboard shows when a delayed task, missed session or recently worked-on task affects the reminder order. The demo's Skip button only covers tasks due back.
- Decide how Done and Undo affect Apple Reminders, achievements, focus history and repeating tasks. Saving after the Undo period could avoid reversing them, but must survive quitting the app.
- Keep the list board's drag order, or agree to remove it. Keep all current editing, keyboard and VoiceOver actions.
- Test real Reminders data, focus, multiple displays, full-screen Spaces, Reduce Motion, Reduce Transparency and Increase Contrast in Xcode.

## Checks

`PLAYWRIGHT=/path/to/playwright node verify.cjs` covers 24 flows. It also checks every situation at 1240, 800 and 390 px in light and dark. Those checks cover sideways scrolling, script errors and network requests. In the redesign, they also cover text size and confirm that Start is the only highlighted action while editing. Text contrast is checked in **Falling behind**. Set `SHOTS=/output/folder` for screenshots.
