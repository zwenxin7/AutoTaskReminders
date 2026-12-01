# TaskReminder

A native macOS menu bar app that reminds you of pending Apple Reminders tasks with large, attention-grabbing popups. Supports habit cultivation with streak tracking.

## Features

- Syncs with Apple Reminders via EventKit
- Lets each newly detected Apple Reminder stay a main task or move directly into Small To-Dos only
- Urgent center-screen popups with deadline-based scheduling
- Smart sorting by priority, deadline proximity, duration, and category
- Habit cultivation with streak tracking and idle-time suggestions
- Mini progress window with timer, persistent progress notes, compact tag mode, and a non-completing "That's It for Now" session action
- Separate persistent Small To-Dos checklist with configurable 30-minute to 4-hour reminders and Apple Calendar sync
- Local behavior analytics with native Swift Charts
- Weekly seven-day review prompts with Later and Skip controls
- Resizable dashboard combining current tasks, reports, sync status, and settings
- Celebration animation on task completion
- Dark mode support
- Customizable active hours, DND slots, reminder intervals
- Sound effects and haptic feedback

## Requirements

- macOS 13.0 (Ventura) or later
- Apple Silicon or Intel Mac

## Installation

Build the standalone app and installer:


```bash
cd TaskReminder
./build_dmg.sh
```

Then drag `build/TaskReminder.app` into `/Applications`, launch it once, and grant
Reminders and Calendar access when prompted. TaskReminder registers itself as a
macOS login item so it can run as a lightweight menu-bar app without Xcode or an
open Terminal window.

For development and testing:

```bash
cd TaskReminder
xcrun swift test
```

Quit the installed copy before running a development build to avoid duplicate
popups and concurrent writes to the same local data. After testing a change,
run `./build_dmg.sh` again and replace the copy in `/Applications`.

To build the reliability upgrade as a separate test application without replacing the
existing installation:

```bash
./build_reliable_app.sh
```

This creates `release/TaskReminder Reliable.app` and a matching DMG with the independent
bundle identifier `com.taskreminder.mac.reliable`. Its Core Data store and preferences are
separate from the original app. Do not run both copies at the same time because both can observe
the same Apple Reminders and Calendar accounts.

## Setup

1. Click the bell icon → Open Dashboard
2. Edit current tasks on the left; review reports and settings on the right
3. Schedule: Set active hours, add DND slots
4. Habits: Create habits (reading, exercise, meditation...)
5. Appearance: Choose popup size, sounds, haptic feedback

## How It Works

1. Reads Apple Reminders and detects deadlines
2. New reminders trigger a classification popup: save as a main task, move to Small To-Dos, or skip for now
3. After a destructive confirmation that only the title is preserved, moving to Small To-Dos first saves a durable, source-linked checklist item, then removes the original Apple Reminder and keeps it out of main-task ranking
4. Scheduler periodically shows popups for urgent tasks
5. Click "Start Task" → mini progress tracker in the corner
6. Track progress with the slider and persistent notes; end an unfinished session with "That's It for Now"
7. Updating progress at 100% completes the Apple Reminder and celebrates
8. Click Later to schedule the free time shown on the button, with Undo and Change afterward. Its menu has other times and a short delay. Long-term session reminders keep Snooze
9. Postponements, progress, active focus time, and completions feed the local seven-day report
10. Habits appear during idle periods or at configured time windows

Small To-Dos are mirrored as all-day events in the `TaskReminder Small To-Dos` Apple Calendar. Pending items move forward with the daily list; rename, completion, reopening, and deletion update the same event.

Reminder-to-Small-To-Do moves are retry-safe. TaskReminder stores the Apple Reminder identifier and a durable cleanup marker with the Small To-Do to prevent duplicates and to finish cleanup automatically after a crash, temporary EventKit failure, list-filter change, or long period offline. Deleting the source is not treated as task completion, so it does not create false completion analytics.

New-reminder classification follows Active Hours and DND, but delaying a task reminder does not postpone it. If another panel is already visible, the classification stays queued and appears immediately after the final blocking panel closes. EventKit change bursts are coalesced into a trailing sync rather than discarded.

## Reliability rollout

TaskReminder uses a durable desired-state outbox for Apple Reminders and Small To-Do Calendar changes. Local data and external intent are committed together; a serial reconciler verifies the requested state, retries transient failures with capped exponential backoff, and safely replays work interrupted by sleep, termination, or a crash. The Dashboard reports `Ready`, `Syncing`, `Pending`, `Degraded`, or `Blocked` instead of treating an unavailable initial snapshot as an empty task list.

The safe production defaults for this build are:

- Reminders: `shadow` — legacy EventKit writes remain authoritative while the outbox verifies them.
- Calendar: `legacy` — direct Calendar writes remain active, with durable intent retained for recovery.
- Scheduler: `dualWrite` — memory remains the read source while a versioned snapshot is written. The exception is the list of new tasks waiting for review, which is loaded at launch so editing a task before its review doesn't skip the review.

Release/QA builds can promote one domain at a time with launch arguments:

```bash
TaskReminder \
  -TaskReminderExternalSyncMode active \
  -TaskReminderCalendarSyncMode active \
  -TaskReminderSchedulerStateMode restore
```

Use `legacy`, `shadow`, or `active` for either external-sync mode; use `memoryOnly`, `dualWrite`, or `restore` for scheduler state. Operation recording stays enabled in every external-sync mode, so switching an executor never discards pending intent. Core Data V2 is forward-only: before a V1 store is migrated, TaskReminder creates and verifies a `Backups/TaskReminder-pre-v2-*.sqlite` snapshot and stops with a blocked-storage Dashboard if backup or migration cannot be validated.

## Tech Stack

- Swift 5.9, SwiftUI, AppKit
- EventKit (Reminders + Calendar)
- Core Data
- Swift Charts (behavior reports)
- CAEmitterLayer (celebration particles)

## License

MIT
