# Plan from the sidebar

Interactive proposal, created November 2026. Open `prototype.html` directly. It uses sample data and no network. **On hold:** on November 30, 2026, the user chose to build `../focus-plan/` in Dashboard first. This has not been added to the Mac app.

## Goal

Planning shouldn't be another task, or something the user has to remember to open the Dashboard for. Today's plan is ready in the sidebar, and normal actions make a task part of it. There is no planning screen or confirmation.

This builds on the Focus and reminder rules in `../focus-plan/`, but replaces its Dashboard planning. It keeps the approved one-click scheduling from `../edge-planning/` and the Today-centered days. The Dashboard stays available but isn't needed for daily planning.

## How planning happens

| What the user does | What it does |
|---|---|
| Nothing | Today shows suggestions that fit the usual focus time. They aren't saved as choices. |
| Starts, finishes or schedules a task, or chooses Later | Adds it to the plan. Its row stays in place. |
| Drags a task | Saves it for that day or week, or sets a time |
| Clicks × | Leaves it out of that day or week |

- **Suggestions have dashed circles.** Tasks the user has chosen have solid circles. Both kinds work the same way.
- **What is suggested:** tasks due today come first. Unless today is already full, at least one weekly priority with no future session comes next. Other weekly priorities, carryover, missed sessions, and late or due-soon tasks are added only if they fit. Tasks due today can go over the usual time. Except for work due today, tasks with a future session aren't suggested.
- **The list doesn't change during the day.** It's made once each morning, so rows don't move or refill after ×. Ignored suggestions don't count as unfinished choices. They can be suggested again only if they still qualify.
- **Weekly priorities:** unfinished priorities from last week appear as suggestions. Working on one keeps it this week. Planning next week is optional, but choices can be added early.
- **Undo** covers each planning change. It keeps a running timer.

## One sidebar

- **Opens without a click:** point at the blue tab for 0.16 seconds. Leave the sidebar for 0.38 seconds to close it. It stays open during dragging, task details and typing.
- **Morning view:** opens once each day and closes after 8 seconds unless it's being used. It replaces the window that opens Calendar for daily planning.
- **Keeps typing in the current app:** pointing, clicking and dragging don't take keyboard focus. Search and edit fields do when needed.
- **Now:** shows the timer, a due session, the next task or free time. It has the sidebar's only highlighted button.
- **Days:** three finished days, Today and six upcoming days. Today is centered and grows first. Other days share the remaining height, with at least two rows each. This replaces the three-row minimum when space is tight. Unfinished tasks in Today are never hidden. Pointing at another crowded day for half a second shows the rest until the sidebar closes.
- **Rows:** the circle finishes a task, and ▷ starts it. Pointing replaces the details with the next free time and × or +. Nothing moves. A time names its day unless it matches the row's day. If there's a deadline on another day, only the session's day appears, such as `✓ Tue`.
- **This Week and Next:** always visible in Plan. + adds a priority's next step to Today.
- **Calendar:** one day, with tasks that don't have a time listed below it.
- **Add or find a task:** pointing shows tasks that aren't already visible. Typing searches tasks and steps. Enter adds the first match to Today, or creates a task if nothing matches.
- **Task details:** click a task's name to change its day, week, times, order, deadline, duration, progress or steps. Day, week, order, time and step changes save right away. Deadline, duration and progress wait for Done. Cancel and Escape discard those edits.

## Dragging

- **To a day:** plans the task for that day. From another day, it moves the task. From This Week or Next, it adds the next step and keeps the priority.
- **Within Today:** changes the order.
- **To This Week or Next:** adds it there and removes it from its old day or week.
- **To Calendar:** hold over the tab for 0.45 seconds, then drop the task on a time. Times snap to 15 minutes. A moved session keeps the grabbed spot under the pointer.
- **Near an edge:** the list scrolls only after the task is held there for 0.35 seconds. Dragging past an edge doesn't move the times.
- Deadlines never change. Choosing a later day or time shows a warning. Escape cancels a drag. Task details offer the same changes from the keyboard.

## Reminders

Reminders still appear separately, in front of the sidebar.

- **Suggestions can prompt a reminder.** There can be at most one in each Availability period, and **Not now** doesn't bring up another task. Without Availability, there are no suggestion reminders.
- Any reminder, plan change or finished session uses up that period's suggestion.
- Planned sessions, missed sessions and chosen delays still appear. After a missed session, the task can return as a suggestion the next morning.
- Later sets a time and adds a suggested task to the plan. From the fourth Later, it asks why, with Start for 5 min and Not today. Not today doesn't need a reason.

**This changes `../focus-plan/`, where an empty Today brought up no suggestions.** Requiring a choice first would make the user remember to plan again. The limits stay the same.

## Decide after trying it

1. Can an ignored suggestion still prompt one reminder in each Availability period? This is the main change. Without it, the user must remember to choose tasks first.
2. Is the morning view helpful, or should the sidebar open only when pointed at?
3. Does opening it accidentally interrupt the user? Test beside apps with controls on the left edge.
4. Are dashed circles clear enough to mean suggested?
5. Which Dashboard tasks still come up often? Settings and Achievements stay there.

## What this prototype leaves out

- It uses sample rules for Reminders, Calendar, ranking and focus history. Reminder hours, Do Not Disturb, weekend mode and per-list Availability aren't included. The app must keep them.
- It doesn't include new-task review, notes, priority editing, long-term setup, Small To-Dos, Pomodoro, multiple timers, recurring tasks or sync errors. The app must keep these. Decide which belong in the sidebar, rather than removing them.
- Resizing sessions, partial sessions, horizontal swipes between days and checking Calendar again after a click are also left out.
- Long-term sessions work like ordinary sessions here. The approved sidebar doesn't allow them to be moved.
- Only one display is shown. Morning opening, hover and focus still need testing on a real Mac.

## Before building it in the Mac app

- Let the current sidebar scheduling work be committed first. Extend `EdgePlanningModel` and its focus handling instead of building another scheduler. Keep its calendar recheck, missed sessions, Undo, VoiceOver and session limits.
- Save suggestions separately from chosen tasks. When the user acts on one, save the action and choice together, or save neither. Also save the morning list and used suggestion periods, so restarting doesn't change the list or repeat reminders.
- Use the same suggestions in the sidebar, Dashboard and reminders. Update session statuses before creating the morning list.
- Automatic suggestions need an exception to the `AGENTS.md` rule to confirm them before applying them. They can appear and prompt reminders, but must not change Reminders, Calendar or saved choices until the user acts. Also replace the rule for reminders in unplanned Availability, and review the rules for equal-height days, Deadlines as the default tab and Other tasks. Do this only after approval.
- Don't open the morning view during a calendar event, Do Not Disturb, screen sharing, full-screen video or sleep. Wait for a suitable time, and open it only once. It must never take keyboard focus.
- Work out free times only for the row being used. This prototype checks every row.
- Keep `+`, × and scheduled times available to VoiceOver and Full Keyboard Access. Say whether a task is suggested. Test Chinese and other input methods in search and the Later question.
- Test opening by accident, dragging past edges, multiple displays, full-screen Spaces, Reduce Motion, Reduce Transparency and long lists in Xcode.

## Checks

`PLAYWRIGHT=/path/to/playwright node verify.cjs` covers 43 flows, including opening, typing in another app, using suggestions, dragging, scheduling, search, reminders, new days and weeks, Undo and keyboard use. Flows use a 320 px sidebar. Each main screen is also checked at 1240, 820 and 390 px, with 248 and 360 px sidebars at 1240 px, in light and dark. These checks cover overflow, contrast, text size, readable task names, completion-circle size and highlighted buttons. The run also checks for script errors and network requests. Set `SHOTS=/output/folder` for screenshots.

Real pointer movement found three problems that code checks missed. Search styles stretched the completion circles, so clicking a result finished the task. Pointing briefly at a crowded day stopped it from expanding later. Dragging past the Calendar's edge scrolled it and changed the drop time. All three are fixed and tested.
