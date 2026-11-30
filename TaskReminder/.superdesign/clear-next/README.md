# One clear next task

Interactive proposal, November 29, 2026. Open `prototype.html` directly. It uses sample data and no network. **This has not been added to the Mac app.**

> **The task choice needs to change.** A study of Availability and reminder timing found that ranking every task doesn't limit how many reminders appear. The user plans the day or week first, so Now, Next and reminders should follow that plan. The rules below show the current prototype, not the recommended behavior. Don't build them in the Mac app. See [Focus plan](../focus-plan/README.md) for the newer proposal.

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
- **Reminder status:** quiet hours show when reminders resume. With no Availability, the prototype warns that regular reminders won't appear. **Remove this warning:** the app is designed to stay quiet in this case (see `Design/task-type-availability-achievements-spec.md`), and that suits someone who plans first.

## Repeated Later

Try **Put off 3 times**. The goal is to notice repeated avoidance and make the task easier to start, without punishing a busy day.

- **The first three Laters are unchanged.** From the fourth, the app shows the count, asks "Is something in the way, or are you procrastinating?" and needs a written reason. Nothing is saved until you confirm. Start for 5 min, Back and Done never need a reason.
- **What counts:** each confirmed Later, including another time or a short delay, from either screen. Shuffle, missed sessions and going Back don't count. Choosing Change after a Later must not count again. Planning in Calendar or the edge panel doesn't count.
- **Each task has its own count.** A big task and its steps share one.
- **What resets it:** one session with at least five minutes of work, more progress or a finished step. The limits are `FREE_LATERS` and `REAL_WORK`. Starting and stopping right away doesn't reset it.
- **Undo** takes back the Later and keeps the reason as a draft. Undoing Done restores the count. Back and Escape also keep the draft.
- **Next time:** "Put off 4 times" and "Last time: ..." appear until the count resets. Long reasons use up to two lines, with the full text on hover.
- **Start for 5 min** is an addition. When it ends, Keep going offers the rest of the planned time.
- **Any text counts as a reason.** Judging length, grammar or sincerity would punish people with good reasons and be easy to get around.

## Recommendations

1. Keep the app's ranking for Now and Next, and always show the late total.
2. Remove the Deadlines column from the Dashboard.
3. Show reminder values after clicking Edit, rather than all the time.
4. **Withdrawn:** allowing regular reminders without Availability. It could remind the user about every task all day. Reminders should follow the plan instead.
5. Ask for a reason from the fourth Later. Try this limit before adding a setting.

## Decide after trying it

1. Should late tasks always come before tasks due soon? The app's ranking can put an important task due tomorrow above a less important late one. The edge panel always puts late tasks first in Today. Try **Falling behind**.
2. Can custom deadline ranges move out of the Dashboard?
3. Is it fine to edit a reminder only after clicking Edit? This would change the at-a-glance rule in `AGENTS.md`, which keeps editable values and progress visible. The Dashboard would also show weekly focus only in Achievements, and the list board would become a list. Update those rules only if this design is approved.
4. How should reminders and the Dashboard follow a day or week plan? No Availability must never mean reminders at any time.

## What this prototype leaves out

- **The current app is a simplified recreation.** Start, Later, Shuffle and opening task rows work. Its other fields are only for display, and its priority labels and card layout are approximate. The timer uses the redesign in both versions.
- Shuffle follows the ranking here. The app picks at random.
- Later uses fixed gaps. It leaves out Change, custom times, partial sessions, missed sessions and calendar checks. See `../smart-later/`.
- Scrolling or arrow keys change values. Removing a deadline, typing exact values, notes, new tasks, Small To-Dos, long-term goals, adding or reordering steps, dragging and Pomodoro are left out. The app would need to keep them.
- The edge panel is left out because `../edge-planning/` also proposes changes to it. Settle both designs before changing its rows.

## Before building it in the Mac app

- Save the Later count and reasons on this Mac, not in Apple Reminders notes, which may be shared. Save each count together with its Later, so a failed save changes neither. Keep both after a restart.
- Don't use `.snoozed` activity events for the count. They stop when activity tracking is off, and Undo doesn't remove them. Keep earlier reasons available in the task's history, separate from progress notes, and delete them with the task.
- Cover every Later path: suggested and custom times, short delays, planned and missed sessions, and big tasks with steps. Keep the reminder open while the question is open. Check the time again when the user confirms. Long-term session Snooze needs a separate decision.
- Decide whether clearing history also clears these counts and reasons. Test typing in Chinese and other input methods, VoiceOver and quitting with a draft open.

- Put the choice in one place that both the scheduler and Dashboard use. Keep checks such as intervals, reminder hours, Availability and open windows separate. With different reminder times for each list, decide whether Availability also affects which task is chosen. If it doesn't, the reminder could differ from the Dashboard's task.
- Decide what Dashboard shows when a delayed task, missed session or recently worked-on task affects the reminder order. The demo's Skip button only covers tasks due back.
- Decide how Done and Undo affect Apple Reminders, achievements, focus history and repeating tasks. Saving after the Undo period could avoid reversing them, but must survive quitting the app.
- Keep the list board's drag order, or agree to remove it. Keep all current editing, keyboard and VoiceOver actions.
- Test real Reminders data, focus, multiple displays, full-screen Spaces, Reduce Motion, Reduce Transparency and Increase Contrast in Xcode.

## Checks

`PLAYWRIGHT=/path/to/playwright node verify.cjs` covers 36 flows. It also checks every situation at 1240, 800 and 390 px in light and dark. Those checks cover sideways scrolling, script errors and network requests. In the redesign, they also cover text size and confirm that Start is the only highlighted action while editing. The repeated Later question highlights only Start for 5 min, and long reasons are limited to two lines. Text contrast is checked in **Falling behind** and the repeated Later question. Set `SHOTS=/output/folder` for screenshots.
