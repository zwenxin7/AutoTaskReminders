# TaskReminder — QA Checklist

## Permanent Regression Gate (Run After Every UI or Data Change)
- [ ] Every text input accepts real keyboard typing: Habit name, mini-progress note, Small To-Do add, Small To-Do rename, and days-before-deadline
- [ ] Habit name can be typed immediately after opening Add New Habit, then Save creates the habit
- [ ] Every visible button has a working action; especially Update Progress, Start Task, Snooze, That's It for Now, Save, Cancel, close, checkboxes, and Sync Now
- [ ] All main windows and popups have an opaque background and a visible border in both light and dark mode
- [ ] Opening Dashboard, Daily Plan, Small To-Dos, a reminder, or mini progress immediately raises it above normal windows from other apps
- [ ] Dashboard returns to normal window priority after the user intentionally switches to another app
- [ ] Current Tasks expands details inline and does not create a second task-details window
- [ ] The urgent task alert is centered, prominent, rectangular, and does not appear transparent
- [ ] Reminder edits to priority, type, Time Duration, difficulty, progress, and due date save on Start Task, Update Progress, and Snooze
- [ ] An alert edit appears immediately in Current Tasks and remains after relaunch
- [ ] Due date can be typed, selected from its attached calendar popover, cleared, and synced back to Apple Reminders
- [ ] Update Progress at 100% completes the local task, completes the Apple Reminder, closes related mini progress, and shows celebration
- [ ] Celebration appears above the closing task/mini window and remains visible for about three seconds
- [ ] Starting a task from Current Tasks behaves exactly like Start Task in the reminder popup
- [ ] Mini-progress Update Progress immediately changes the Current Tasks percentage and persists after relaunch
- [ ] Mini progress can collapse into a small tag; clicking the tag restores the full window without losing timer, notes, or progress
- [ ] Mini progress "That's It for Now" saves the unfinished session and closes without completing the task
- [ ] Only Update Progress at 100% completes the task and shows the expected celebration
- [ ] Progress notes appear under the task in Current Tasks and near the percentage in the next reminder popup
- [ ] Progress notes retain their text, percentage, timestamp, and survive sync/relaunch
- [ ] Mini timer pause, sleep, wake, and relaunch do not count inactive time and do not lose sessions or notes
- [ ] A running task mini window suppresses other main-task alerts, while Small To-Dos can still appear
- [ ] A recently progressed unfinished task is skipped for the next main reminder
- [ ] Snooze saves alert edits and creates a global 30-minute quiet period
- [ ] Must Do never offers Low priority, and legacy Must Do + Low is normalized to Medium
- [ ] Difficulty and due date still affect tier, score, reminder order, frequency, and snooze behavior
- [ ] Daily Plan defaults to the ranked top five, preserves manual changes, and limits active reminders to the left column
- [ ] Small To-Dos stays compact in the top-left, persists, repeats at its configured interval, and does not enter main-task ranking
- [ ] Core Data migration/relaunch preserves tasks, metadata, habits, Small To-Dos, behavior history, and settings
- [ ] A legacy Small To-Do store migrates with its existing items intact and accepts the optional source Reminder identifier
- [ ] Sync Now updates Apple Reminders without duplicating records or erasing local metadata
- [ ] Behavior reports still deduplicate progress/completions and exclude paused, sleeping, and closed-app time

## Reliability Promotion Gate

- [ ] `xcrun swift test` passes with only isolated in-memory or temporary SQLite stores; no test creates `~/Library/Application Support/xctest`
- [ ] A populated V1 store is backed up, migrated to V2, reopened, and every legacy field is verified
- [ ] A corrupt/incompatible store opens the blocked-storage Dashboard and does not start schedulers, observers, analytics backfill, or EventKit execution
- [ ] Local task/Small To-Do mutation and its outbox operation both commit or both roll back under an injected save failure
- [ ] Ten concurrent sync requests execute serially and produce the required trailing pass
- [ ] Relaunch recovers `inFlight` operations; crash-before-execute, crash-during-execute, and external-success-before-ack do not duplicate effects
- [ ] Rapid edits apply only the newest generation; due-date clear remains distinct from unchanged
- [ ] Reminders denial leaves Small To-Dos, reports, and fixed-window habits working; Calendar denial does not block Reminder reconciliation
- [ ] Same-day restart restores scheduler state only after promotion to `restore`; cross-day restart clears snooze and skipped-habit state only
- [ ] Reminder shadow mode completes at least 50 mutations plus one injected EventKit failure with no discrepancy before promotion to active
- [ ] Reminder active mode completes the same sample before Calendar is promoted; transfer recovery is promoted last
- [ ] The installed DMG build passes three relaunches, sleep/wake, midnight rollover, forced EventKit failure, and immediate kill/relaunch after mutation
- [ ] The installed and development copies are never running simultaneously; `CFBundleVersion` increases for every distributed build

## Menu Bar & Startup
- [ ] App launches with no Dock icon
- [ ] Bell icon appears in menu bar
- [ ] Clicking bell opens the menu and shows "Small To-Dos"
- [ ] Menu contains only Open Dashboard, Plan Today, Small To-Dos, and Quit
- [ ] "Open Dashboard" reuses one resizable dashboard window
- [ ] "Quit" terminates the app
- [ ] App auto-starts on login (after reboot)

## Reminders Integration
- [ ] First launch prompts for Reminders permission
- [ ] All reminders lists appear in Dashboard → General
- [ ] New reminder in Reminders.app triggers TaskFormView within 5 seconds
- [ ] With the menu bar bell running, leave Dashboard closed and another app active; a newly eligible Reminder is checked and presented without opening TaskReminder first
- [ ] If the EventKit change notification is missed, the five-minute fallback sync publishes the snapshot and triggers an immediate eligibility check
- [ ] Opening Dashboard does not reset reminder timestamps or create another task timer, sync timer, or EventKit observer
- [ ] New-reminder classification still appears outside Active Hours and during DND; those settings suppress later work reminders, not task ingestion
- [ ] If another popup blocks classification, closing the final blocker presents the queued TaskFormView immediately
- [ ] Several rapid EventKit change notifications coalesce without losing the final new Reminder
- [ ] The new-reminder form offers Save, Skip for Now, and a separate "Move to Small To-Dos Only" action
- [ ] Move requires a destructive confirmation explaining that only the title is copied and Reminder details are deleted
- [ ] Move creates exactly one Small To-Do, removes the original Apple Reminder, and removes the item from the main task list and today's saved plan
- [ ] Move does not record a main-task completion or import a false Apple Reminders completion into behavior reports
- [ ] If the Small To-Do cannot be saved, the Apple Reminder remains unchanged and the form shows an error
- [ ] If Apple Reminder deletion fails, the newly staged Small To-Do is rolled back and the form remains open with an error
- [ ] Retrying or double-clicking Move for one source Reminder never creates duplicate Small To-Dos
- [ ] Two different Apple Reminders with identical titles can each become a distinct Small To-Do
- [ ] After a crash between save and source deletion, relaunch suppresses the source from main tasks, retries deletion, and retains one Small To-Do
- [ ] After a crash just after source deletion, relaunch purges stale main-task metadata and today's-plan IDs even though source cleanup was already finalized
- [ ] Pending source cleanup retries by stored Reminder ID even if the source changed lists, is outside the analytics window, or is already missing
- [ ] Reminder deleted in Reminders.app removes local metadata
- [ ] Permission denied leaves a stable empty state and Sync Now reports the failure
- [ ] Granting Reminders access while TaskReminder remains open restores automatic detection without an app restart

## Task Popup (Urgent)
- [ ] Popup appears centered on screen, floating above all windows
- [ ] Task title, priority badge, category badge, duration shown
- [ ] Deadline countdown shows correct days remaining
- [ ] Progress slider works (minus/plus buttons + drag)
- [ ] "Update Progress" saves all edited task fields before closing
- [ ] Updating to 100% automatically completes the task and shows celebration
- [ ] "Start Task" opens mini progress window and closes popup
- [ ] "Snooze" closes popup and blocks re-show for configured delay
- [ ] Encouragement text changes at 25%, 50%, 75%, 100%
- [ ] Overdue task shows red "Overdue!" badge
- [ ] Popup can be dragged by background

## Habit Popup
- [ ] Habit popup shows habit name, category, streak count
- [ ] "Skip Today" marks habit as skipped for today
- [ ] "Start Habit" opens mini progress window
- [ ] "Done" records completion and updates streak
- [ ] Streak shows correct fire icon for 7+ day streaks

## Mini Progress Window
- [ ] Opens in bottom-right corner after "Start Task/Habit"
- [ ] Timer counts elapsed time in MM:SS format
- [ ] Pause/Resume stops and starts timer
- [ ] "Update Progress" immediately updates the percentage in Current Tasks
- [ ] Notes field saves to session history
- [ ] Session history timeline shows all segments
- [ ] Orange border appears when elapsed > estimated duration
- [ ] Switching apps or Spaces collapses every full progress window into one 56×56 bottom-right bell companion without stopping timers
- [ ] The companion remains visible while TaskReminder is inactive and follows the active Space without activating TaskReminder
- [ ] One to three active items render stable progress-ring segments with running, paused, and overtime colors plus a count badge
- [ ] Clicking the companion opens the live task selector; Return opens the selected task and Escape returns to the icon
- [ ] Selecting a task restores only its full Mini Progress window; its collapse button returns to the shared companion
- [ ] Clicking another app, the desktop or another TaskReminder window folds the open timer strip, session details or task selector to the ring; the click still works there, and timers and drafts are kept
- [ ] Clicks inside the timer, its menus, the Force End confirmation and input-method candidates keep it open
- [ ] Finishing one of several tasks refreshes the companion; finishing the final task removes it
- [ ] Sleep/wake and relaunch restore active timers directly into companion mode without opening Dashboard or full progress windows
- [ ] Full-screen Spaces, three rapid Space switches, and multiple monitors keep exactly one companion inside the visible bottom-right margin
- [ ] Reduce Motion replaces window movement, spring, and breathing with a short fade
- [ ] "That's It for Now" saves progress below 100%, notes, and session time, then closes without celebration
- [ ] At 100%, "That's It for Now" is disabled and "Update Progress" performs completion and celebration
- [ ] Max 3 active Mini Progress items; a 4th shows an error

## Keyboard Input
- [ ] Habit name accepts letters, spaces, non-ASCII input, deletion, and replacement
- [ ] Mini-progress notes accept text and Return stores the note
- [ ] A note still saves when Update Progress or That's It for Now is clicked without first pressing Return
- [ ] Small To-Do quick-add accepts text and Return adds the item
- [ ] Existing Small To-Do titles can be edited and saved
- [ ] Days-before-deadline accepts and stores numeric input

## Small To-Dos
- [ ] The pill's basket (left of Dashboard) and Menu bar → "Small To-Dos" both unfold the list just above the pill, ready to type; the basket shows how many are left
- [ ] Escape, the basket again, Dashboard, + or a click elsewhere folds it back; only one panel is open above the pill
- [ ] Return adds a non-empty item and the field stays ready for the next one
- [ ] Empty or whitespace-only titles are rejected
- [ ] Editing a title saves after Return or focus leaves the field
- [ ] Checkbox moves an item to the folded "Done today"; unchecking moves it back
- [ ] Trash button permanently deletes the selected item
- [ ] Closing and reopening the app preserves active items
- [ ] Completed items stay visible for the current day and archive after the date changes
- [ ] With pending items, the basket first shakes after the configured interval, not at launch, and nothing opens by itself
- [ ] Folding the basket by any path restarts the configured countdown exactly once
- [ ] Interval choices 30, 60, 90, 120, 180, and 240 minutes schedule correctly
- [ ] Restarting or sleeping preserves the absolute deadline; an overdue reminder appears after wake/login when allowed
- [ ] Active Hours and DND suppress the basket's shake
- [ ] An overnight DND slot such as 22:00–07:00 suppresses reminders on both sides of midnight
- [ ] A running task mini progress window does not suppress Small To-Dos
- [ ] Another centered popup defers the shake until that popup closes
- [ ] Turning off "Small To-Do reminders" stops the shake but keeps the basket
- [ ] First Small To-Do sync requests Apple Calendar access
- [ ] Adding an item creates one all-day event in "TaskReminder Small To-Dos"
- [ ] Renaming an item updates the existing event without creating a duplicate
- [ ] Completing and reopening an item toggles the event's `[Done]` title
- [ ] An incomplete item carried into a new day moves its Calendar event to the new day
- [ ] Deleting an item removes its linked Calendar event

## Settings — General
- [ ] Days before deadline stepper works (1-14)
- [ ] Reminder interval picker has all options
- [ ] Snooze delay picker works
- [ ] Minimum priority filter works
- [ ] "Only Must Do" toggle filters correctly
- [ ] Synced lists multi-select updates live

## Settings — Schedule
- [ ] Active time range pickers work
- [ ] DND slots can be added/edited/deleted
- [ ] Weekend mode toggle works
- [ ] Small To-Do reminder toggle works
- [ ] Manual holidays can be added/deleted

## Settings — Habits
- [ ] Habit list shows all created habits
- [ ] "Add New Habit" opens form with all fields
- [ ] Editing habit pre-populates form
- [ ] Deleting habit removes it from list
- [ ] Habit config toggles (weekends, free time, holiday boost) work

## Settings — Appearance
- [ ] Popup size segmented control changes popup dimensions
- [ ] Sound toggle + volume slider work
- [ ] Sound preview button plays selected sound
- [ ] Haptic toggle enables/disables feedback

## Unified Dashboard
- [ ] Current Tasks and the report/settings page are visible in one window
- [ ] The split divider and window resizing keep both panes usable
- [ ] Expanding a task edits details inline without opening another window
- [ ] Start Task opens the same mini progress experience as a reminder popup
- [ ] Update Progress immediately updates the main record and Apple Reminders fields
- [ ] Snooze and Start Task also save edited priority, type, Time Duration, difficulty, progress, and due date before closing
- [ ] Changing or clearing due date from any task-alert action updates the Apple Reminder
- [ ] Sync Now shows syncing, success/failure, and last-sync time
- [ ] Analyze 7 Days refreshes the period ending yesterday
- [ ] Habit and DND editors expand inline and accept keyboard input

## Behavior Reports
- [ ] Snoozing once adds exactly one count at the task's difficulty
- [ ] Lowering and restoring progress does not double-count completed percentage
- [ ] Focus efficiency excludes progress without active mini-window time
- [ ] Paused time, sleep time, and time while the app is closed are excluded
- [ ] Daily Completion shows main-task percentage and Small To-Do count for all seven days
- [ ] Time Distribution starts at the earliest active hour and ends at the latest
- [ ] External Apple Reminders completions are imported once without duplication
- [ ] Clear Behavior History requires confirmation and clears report data

## Weekly Report
- [ ] Report weekday and time can be changed in Dashboard
- [ ] Due prompt offers View Report, Later, and Skip This Week
- [ ] View Report opens Dashboard at the report section
- [ ] Later asks once more about three hours later
- [ ] DND, inactive hours, and another centered popup defer the prompt
- [ ] A missed prompt is offered after the next launch or wake
- [ ] A period with no activity is silently marked handled

## Dark Mode & Appearance
- [ ] All text readable in dark mode
- [ ] All text readable in light mode
- [ ] System appearance change propagates immediately
- [ ] Custom accent color renders correctly in all views

## Celebration & Feedback
- [ ] Task completion shows confetti animation
- [ ] Habit completion shows fire animation (if > 7 day streak)
- [ ] Haptic feedback fires on completion
- [ ] Sound plays on popup appearance (if enabled)

## Edge Cases
- [ ] App doesn't crash with 0 reminders
- [ ] App doesn't crash with 0 habits
- [ ] App doesn't crash when EventKit permission denied
- [ ] App handles computer sleep/wake gracefully
- [ ] App handles midnight transition (clear skip lists)
- [ ] Rapid popup open/close does not leak windows
- [ ] Dashboard window opens only once (no duplicates)
- [ ] Empty task title is rejected gracefully
- [ ] Very long task/habit names display without layout breakage
- [ ] System clock change backward/forward handled correctly

## Smart Later
- [ ] The button shows a time that avoids timed calendar events, plans and quiet hours. Changing the duration or deadline updates it.
- [ ] Add an event at the displayed time just before clicking. Nothing is scheduled, and a new time appears.
- [ ] Click Later. The popup closes, Calendar stays closed, the deadline is unchanged, and the confirmation appears above the companion without taking focus.
- [ ] Hover over the confirmation for more than 8 seconds. It stays open, then closes about 8 seconds after the pointer leaves.
- [ ] Use Change, then Undo. The original session and reminder return, and popup edits are kept. Repeat during a planned session.
- [ ] In Other times, use the mouse wheel, precise entry and keyboard. Check that hover panels aren't clipped and that Escape closes the menu.
- [ ] Choose "Remind me" in 1 minute, then restart the app. The reminder returns, and other tasks are not paused for the full delay.
- [ ] Let a planned session pass during a calendar event. One missed reminder appears after the event. Starting and stopping a session does not show it as missed.
- [ ] Start a planned task late and keep its timer running. The next planned reminder appears at its own time, names the running task, and suggests a time after it should finish. Later moves only the next session. Pausing the timer removes the running-task lines.
- [ ] Turn off Calendar access. No time is suggested, but custom times and short delays still work.
- [ ] Add an arrival alert in Apple Reminders, then change the deadline in TaskReminder. The arrival alert remains.
- [ ] Check VoiceOver, light and dark mode, multiple displays, full-screen Spaces, an open timer and a long task title.
