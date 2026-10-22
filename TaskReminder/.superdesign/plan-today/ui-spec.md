# Calendar plan prototype and implementation contract

Only HTML prototype files change in this round. No native scheduler, Calendar, Reminders, data store, installed app, or user preferences are modified.

## Planning

- Today reads the same conceptual day as Weekly Calendar: recurring availability occurrences, task-type/list IDs, all-day context, timed local/external events, protected long-term anchor, and scheduled short-term tasks. Sample fixtures stand in for that integration here.
- Each task block has its own plan date, task ID, start minute, duration, and reminder state. Due date remains unchanged. A calendar-imported short-term block counts toward four short-term slots; a protected anchor reserves the fifth slot.
- Availability is typed: Study 09:00–12:00; Career/Study 13:00–17:00; Personal 19:00–21:00. Busy fixtures and protected anchor consume available time. Blocks must fit completely inside a matching interval. Half-open overlap rules allow adjacent blocks.
- Dragging task cards onto the calendar chooses a 15-minute-snapped start; task estimates provide default duration. Existing blocks drag to move; their bottom handles resize. Schedule/Edit dialog provides the equivalent keyboard-accessible controls. Invalid placements leave the original state intact and explain the reason. Protected anchor and calendar events cannot be changed in Plan Today.
- Upcoming Deadlines and Overdue Tasks exclude planned/completed task IDs. Removing a planned task restores it to its source. Range filters remain independent of schedule time.

## Proposed reminder behavior (prototype simulation)

- The confirmed schedule owns reminder timing for scheduled short-term tasks. Unconfirmed drafts cannot trigger. Editing time, duration, or deleting a block pauses reminder simulation until reconfirmed, preserving valid task completion/start/snooze state.
- Only a pending task inside `[start, end)` can trigger. It can trigger once, then again only after an explicit snooze whose deadline remains within the block. Future tasks and other ranked candidates do not interrupt this block.
- DND, an existing popup, or an active focus session delay presentation. If the blocker clears while the slot is still open, present once. Late wakeup/clock jumps inside the window also present once. Clock moves backward must not retrigger the same reminder. Exhausted windows surface Needs replan instead of firing a stale popup.
- Start focus marks the task in progress and suppresses further start reminders. Finish marks it completed and excludes it from future reminders. Snooze beyond slot end is rejected and offers rescheduling; it must not imply a reminder will occur outside availability. Finishing after the end can still record completion of a started task.
- A simulated expired task can be replanned into a new valid slot. Rescheduling resets that block's pending delivery state. The prototype shows start time, duration, and planned window on its simulated task popup.

## Native implementation work required later

DailyPlanManager currently stores only IDs. Add durable task-linked day-plan blocks with timezone-aware Date start/end, plan revision/confirmation state, and delivery/snooze/active/completed markers; reconcile deleted/completed reminders and day rollover. Calendar rendering and Plan Today must share these blocks instead of copying them into unrelated ScheduleEvents. Keep task deadlines independent.

TaskScheduler currently chooses ranked availability-eligible tasks with per-task lastPopupTimes, blocking-popup checks, focus-session checks, active hours, DND, and global snooze. Route scheduled block delivery through the same presentation checks, ensure scheduled tasks cannot also fire through the ordinary candidate pool, and make interval/exhaustion handling explicit. Persist state across restart and reconcile changes to Calendar events, availability, task duration/type, DST, timezone, and system time. A schedule revision must not carry an obsolete pending callback. Protected-anchor delivery retains its own coordinator path.

Before native implementation is accepted, test start boundaries, end exclusion, delayed popup delivery, snooze crossing end, repeated ticks, popup/focus blockers, completion/removal, confirmed edits, restart/late launch, source synchronization, and plan rollover. The HTML demonstration below does not prove native popup integration.
