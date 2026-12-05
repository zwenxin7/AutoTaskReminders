# Add a task from the pill

Interactive prototype, created December 1, 2026. Open `prototype.html` directly. It uses sample data and no network. **Built in the Mac app on December 1, 2026** (`AddTaskController`, `NewTask.swift`), with the window closing after each task. Since December 4, 2026, tasks added here are never reviewed, rated or not. On December 5, 2026, Start (⌘Return) was added beside Add: it adds the task and starts its timer in one click.

## Goal

The user asked for the pill to show only Dashboard's icon, with a + where the word "Dashboard" is. Clicking + opens a window for adding a task.

## The pill

- The icon and + each take half of the old 102 px button, so the pill keeps its size. Each can be clicked anywhere in its 51 × 56 px half.
- Both stay in place as the timer grows to the left, and both are there with no timer.
- Hovering shows Open Dashboard or Add a task. VoiceOver uses the same names.

## The add window

It opens above the pill, ready to type. It replaces today's separate review for tasks that are rated here.

| To do this | Do this |
|---|---|
| Add quickly | Type a name and press Return. Everything else is optional. |
| Set the priority | Click or drag on the map, or use the arrow keys. |
| Change Due, Time or Difficulty | Hover over a value for 0.3 seconds to show the app's wheel, then scroll. Scrolling down moves to later or larger values. Click to type an exact value. |
| Choose the list | Use the menu at the bottom left. It starts on the default Apple Reminders list. |
| Close | Press Escape, or click + or anywhere outside. The draft stays, with a dot on +. Clear removes it. |

- **Rated:** the task is saved without a second window. Due uses the review's urgency rules until the user changes the date. As in the review, a rated task always has a date.
- **Not rated:** saved without a review (changed December 4, 2026; it used to open the review an hour later). The task stays unrated and has no due date unless the user picks one.
- **After adding:** a message shows the list and due date for 8 seconds, or longer while the pointer or keyboard focus is on it. Undo removes the task and brings its details back, unless there's a newer draft. In that case, it only removes the task.
- **If saving fails,** everything stays, and Add becomes Try again.
- **Values:** these use the app's existing hover wheel. Hovering alone doesn't change anything. While typing an exact value, an invalid one turns the field red. Escape or clicking elsewhere keeps the old value. If the window is narrow, the fields move below the map.
- **Timer:** it keeps running. Only one panel is open above the pill at a time, so opening the timer closes this window and keeps the draft.

Timed reminders, long-term goals and Move to Small To-Dos stay in the review, so tasks added here don't get them. Steps and notes stay in task details.

## Before building it in the Mac app

- Change `DesktopCompanionPill`. It draws both the ring and the strip, so one change covers both. Keep `dashboardButtonWidth` at 102 for the pair. Today, full session details open above the strip. They would close for this window, keeping unsaved notes and progress.
- The passive pill must never take focus. Only clicking + may do that, so the user can type. When the window closes, return focus to the previous app, unless the user clicked somewhere else.
- Count the add window as an open panel in the outside-click code. Keep its protections for double-clicks, input-method text and child windows such as the list menu.
- Keep the draft in the controller, not the view. Decide whether it should survive quitting the app. Keep it when the display or Space changes.
- Create the task with `createReminder`. It needs a way to keep the same identity on a retry, as `addStep` does, so an unclear result can't create a duplicate. For ordinary tasks, its retry identity must not create a step relationship.
- Run creation inside `syncGate`, then save the rating and details and mark the reminder as known before another sync can see it. Otherwise, the review could open for a rated task. If the reminder is created but its details aren't saved, keep them and retry only that part.
- An unrated task still has its details saved, so no sync treats it as new. Only a task whose details failed to save is queued for review.
- Undo uses `deleteReminder` and must also remove the task's saved details and its place in the review queue. If the task has changed, started or been planned since it was added, don't delete it. Say why instead.
- Leave out Ideas and read-only lists. Handle missing Reminders access, a deleted list and no default list without losing the draft.
- Don't let an automatic popup cover this window or take focus while the user is typing. Planned reminders must still appear on time.
- Use `PriorityMapView` at its reminder size and the `CompactHover` controls with their exact-entry options. Due needs a None value. Support VoiceOver, Full Keyboard Access, Reduce Motion and right-to-left layouts.
- After approval, update the Dashboard companion rule in `AGENTS.md` for the icon and +, and add the rules for this window.

## Decide after trying it

1. ~~Should an unrated task wait an hour for review?~~ Decided December 4, 2026: never review tasks added here.
2. After adding a task, should the window stay open for another? It closes now, so adding another takes one more click.

## What this prototype leaves out

It doesn't save between visits. Clicking the ring with three sessions doesn't open the session picker, and there are no full session details. It also leaves out timer alerts, reminders that appear while typing, missing access, multiple displays and Spaces. The wheel uses one column for every value. In the app, Time has separate hour and minute columns, and dragging works too.

## Checks

`PLAYWRIGHT=/path/to/playwright node verify.cjs` runs 11 checks. They cover the pill's size and button positions, quick add, blank names, due dates, changing values, the map, drafts, Undo, failed saves and the timer. Layout, cut-off text and contrast are checked in nine examples, in windows 1000, 390 and 360 px wide, in light and dark. Set `SHOTS=/output/folder` for screenshots. These checks don't cover the Mac app.
