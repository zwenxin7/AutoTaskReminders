# Priority graph

Interactive prototype, December 1, 2026. Open `prototype.html` directly. It uses no network.

> **Waiting for approval.** Nothing in the Mac app has changed.

All tasks and dates are made up, and changes last until you reload. Moving, rating, resetting and saving a position work, as do opening tasks and changing progress. Focus, Deadlines, the cards and task lists, and Start, Complete, Add subtask and date editing are placeholders.

## What the user asked for

> when adding a task it is listed on the axis line, in dashboard, I want a graph that has that axis, with all tasks as points on the axis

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
- **Not rated:** tasks without a saved position stay below the graph and are never given a made-up position. Six or fewer show their names. With more, each is a small ring whose name appears on hover.
- **Colors:** points use Apple Reminders list colors. Tasks without a list are gray. List names appear above the graph, and task names help when colors are similar.
- **Names:** names appear beside points where they fit, starting with open tasks and then the highest-ranked. The others appear on hover or keyboard focus.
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

- Light and dark mode, at full width and at 760, the app's minimum window width. Not every sample set was checked in every combination.
- Typical, few, many (74 tasks, 14 not rated), overlapping, none rated and no tasks. In each set with tasks, every task was in a marker or Not rated, and markers were at least 22 points apart. All 74 tasks were in the list, which didn't scroll sideways at 760.
- Mouse: dragging a point and a Not rated task, opening a numbered marker, and opening a second task while the first had unsaved changes.
- Keyboard: moving between points, opening and closing a numbered marker, opening and closing a task, moving a draft on the small map and tabbing to Save.
- Scripted: reaching every point with the arrow keys, canceling a drag with Esc, saving and resetting without changing the deadline, and keeping only unsaved details open.

Not checked: VoiceOver, Safari or a native SwiftUI version.
