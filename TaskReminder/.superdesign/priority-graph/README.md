# Priority graph

Interactive prototype, December 1, 2026. Open `prototype.html` directly. It uses no network.

> **Approved on December 1, 2026, for the map only.** The user said: "only add the priority map. don't change other things." It is now in the Mac app's source. See [In the Mac app](#in-the-mac-app). The rest of this file describes the prototype.

All tasks and dates are made up, and changes last until you reload. Moving, rating, resetting and saving a position work, as do opening tasks and changing progress. Focus, Deadlines, the cards and task lists, and Start, Complete, Add subtask and date editing are placeholders.

## What the user asked for

> when adding a task it is listed on the axis line, in dashboard, I want a graph that has that axis, with all tasks as points on the axis

After seeing the first version, the user said:

> I have over 40 tasks. don't display the task name directly or else it would be a chaos, display them when the mouse hovers on them. make it smooth.

Names now appear only on hover, or with keyboard focus for accessibility. The prototype opens with 45 tasks. The rest of the hover and animation details are proposals.

## Axes, from the app

These come from `PriorityMapView`, `PriorityAssessment` and `TaskRanker`:

- **Axes:** Importance runs from "Small impact" on the left to "Core goal / large impact" on the right. Urgency increases toward the top. Both are saved from 0 to 1, without numbers on screen.
- **Quadrants:** dashed lines at 0.5 separate Handle soon (top left), Prioritize (top right), Can wait (bottom left) and Make time (bottom right). They have no colors and aren't saved. The prototype's list puts a task exactly on a line in the upper or right quadrant.
- **Wording and priority:** these change at one third and two thirds, not at the dashed lines. Importance alone sets Low, Medium or High, so a task in Prioritize can be Medium.
- **Edges:** points stay fully visible at the edges. Their saved positions don't change.

## Proposed rules

### Placement

- The graph goes directly below Focus. When Home's content is at least 860 points wide, the four existing cards move beside it. Otherwise, they go below it. Focus, Upcoming Deadlines and the task lists stay as they are, and nothing is added to Today.
- With no tasks, the graph is hidden and the existing All Caught Up message remains.

### Tasks shown

- **Included:** every unfinished top-level task that the app has synced, whatever the reminder filters. Build it from unfinished `topLevelTasks`, ordered by `TaskRanker.ranked`. Don't use `sortTasks`, which applies the Must Do and minimum priority filters. Dashboard's task lists use it today, so the graph could show more tasks than they do. This proposal doesn't change them.
- **Steps:** they share their task's point, because the app gives them the same position. Hovering over the point shows how many are done.
- **Not included:** finished tasks, Ideas and Small To-Dos.
- **Not rated:** tasks without a saved position stay below the graph and are never given a made-up position. Each is a small ring whose name appears on hover.
- **Colors:** points use Apple Reminders list colors. Tasks without a list are gray. List names appear above the graph, and the hover card names the list for a single task, for when colors are similar.
- **Names:** the graph shows no task names until the user hovers over a point or moves keyboard focus to it. The card for one task shows its full name, list, rating and due date. A numbered marker's card shows up to 10 names and how many more there are; clicking the marker lists them all. Opening a task shows its name in the details. Show list shows every name.
- **Smooth hover:** the closest marker within 24 points grows slightly, and its card appears. A click or drag always uses that same marker. The card fades in, then glides between points in 0.16 seconds. It waits 0.09 seconds before hiding, so it doesn't flash between points. When a position is reset, or changed on the small map, the point glides there if its marker is still shown. While the user drags a point, it and its card follow the pointer without delay. If Reduce Motion is on, nothing animates.
- **Overlaps:** points less than 22 points apart share one numbered marker, at the exact position of its highest-ranked task. The other tasks can be up to 22 points away, possibly across a dashed line. Click the marker to choose a task. Opening one shows its exact position on the small map.

### Opening and moving

- **Open:** click a point to open the existing task details below the graph. A numbered marker takes one more click. Opening another task closes details without changes and keeps details with unsaved changes open.
- **Move:** drag a point to propose a new position, or drag a Not rated task onto the graph. This opens the task with the position as a draft. A dashed ring marks its saved position. Save keeps the new position, and Reset position discards it. As in the app now, closing the details also saves. Esc cancels a drag. Deadlines never change.
- **Numbered markers can't be dragged.** To move a task in one, open it and use its small map. The small map stays because `AGENTS.md` requires it in Dashboard details.
- **Keyboard:** Tab reaches the graph. Left and Right go through every point by importance, and Up and Down by urgency. Return opens a task or numbered marker. Esc closes a marker's task list. The small map moves a draft with the arrow keys, 0.08 at a time, as in the app.
- **Read every task:** Show list replaces the graph with all tasks grouped by quadrant, followed by Not rated. Points also have full accessibility labels.

## Data limits

- **Urgency doesn't change over time.** The app saves the urgency the user chose. Near a deadline, ranking uses the higher of that and the deadline's urgency, but the saved position doesn't change. A task due today can therefore stay low on the graph. Its details show the app's existing message. Moving points automatically would show something other than where the user put them.
- **Not rated can mean different things.** The task may be new, an older task without a position, or a timed reminder, which the app saves without one. The position alone doesn't show which.
- **Before building:** rating a task here must not skip the review of a new task. The build also needs to decide whether timed reminders can be dragged onto the graph, because a position changes how they are ranked.
- **No history:** only the latest position and when it was set are saved, so the graph can't show how a task has moved.

## Checks

Checked in the app's built-in browser, a Chromium browser, on December 1, 2026:

- **Layout:** light and dark mode, at full width and at 760, the app's minimum window width. Not every sample set was checked in every combination.
- **Sample sets:** 45 tasks (6 not rated), 74 (14 not rated), 15, 3, overlapping, none rated and no tasks. In the current version at 760, every task was in a marker or Not rated, and there were no task names on the graph. Before the hover change, the list had all 74 tasks and didn't scroll sideways. Grouping hasn't changed.
- **Mouse, current version:** hovering over a point and numbered markers, clicking just beside a point, opening a numbered marker, and dragging a point and a Not rated task.
- **Motion:** timed checks showed the card gliding between points and waiting before it hid. Reduce Motion wasn't tested.
- **Keyboard, current version:** the arrow keys reach every marker and show its card, and Esc closes a numbered marker's list. Opening and closing a task, moving a draft on the small map and tabbing to Save were checked before the hover change.
- **Before the hover change:** canceling a drag with Esc, saving and resetting without changing the deadline, and keeping only unsaved details open.

Not checked: VoiceOver, Safari or a native SwiftUI version.

## In the Mac app

- `PriorityGraphRules` has the placement, grouping, pointer, keyboard and card rules. `PriorityGraphView` draws the map. How positions are saved didn't change.
- **Dashboard:** the map is beside Focus when Home's content is at least 892 points wide, so each has at least 440 points. Both cards are the same height, and the map's plot grows up to 480 points to use the space. Narrower, the map goes below Focus at full width. The user asked for this on December 1, 2026, because both cards had empty space in the middle. Unlike the prototype, the four cards below stay where they were. With no tasks, the map is hidden and Focus uses the full width.
- **Task details:** the map uses the existing details. Reset position appears only in details opened from the map, when the position has changed. Opening another task closes details only when nothing is in progress. Details with unsaved changes, an open tool or steps stay open, because steps can have their own unsaved edits.
- **Waiting for review:** these tasks open with a click but can't be dragged, because a new task gets its position during its review. At first, saving any details before the review could also make the app skip it after a restart. That bug was fixed separately on December 1, 2026. Waiting reviews now come back after a restart, and the review opens with the task's latest details.
- **Timed reminders:** their saved data doesn't distinguish them from other Not rated tasks, so they can be dragged onto the map. As in the existing details, saving a position changes how they are ranked.
- **Keyboard:** Return opens a task's details, but keyboard focus stays on the map. Press Tab to reach the details.
- **Tests:** `PriorityGraphTests` checks the rules and the real map with made-up tasks. It covers light and dark mode, wide and narrow widths, hovering, clicking, dragging, Reset position, canceling a drag with Esc, numbered markers, the keyboard and the review safeguard. It doesn't save any tasks. Set `TASKREMINDER_UI_OUTPUT` to an existing folder to save screenshots. VoiceOver itself and Reduce Motion weren't tested.
