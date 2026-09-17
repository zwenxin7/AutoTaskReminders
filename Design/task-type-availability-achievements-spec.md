# TaskReminder: Task Types, Availability, Anchors, Small To-Dos, Achievements, and Dashboard

Status: Approved for source implementation  
Approved UI: side-by-side Dashboard layout reviewed on 2026-09-16  
Workflow: source changes and source tests first; Xcode validation by the user; package/install only after a separate explicit request

## Product goal

TaskReminder should understand where every Apple Reminder came from, remind only during user-defined time for that kind of work, protect long-term work without overriding those boundaries, keep Small To-Dos reliably recurring, celebrate measured progress, and present all of this in one compact Dashboard.

## Global rules

1. Apple Reminders is the source of truth for main-task identity, completion, title, due date, and list membership.
2. TaskReminder always reads every Apple Reminders list. The legacy synced-list selection must not hide lists or tasks.
3. The existing TaskCategory values (Must Do and Want To Do) remain a separate property. They are not Task Types.
4. Automatic reminder windows must respect Schedule Active Hours. DND and blocking-popup rules continue to apply where specified below.
5. A deadline that passes while presentation is blocked remains overdue. It is presented on the next scheduler check after every applicable gate becomes clear; it is not restarted from the unblock time.
6. Classification, Plan Today, Small To-Dos, Habits, and long-term flows remain distinct presentation flows.
7. Direct feedback caused by the user's own completion action may appear immediately, including outside Active Hours.
8. No implementation in this project may require Kubernetes or a new external dependency.

## Phase 1 — Task Type

### Definition

- Every main task has one Task Type.
- Task Type is exactly the Apple Reminders list containing that reminder.
- Stable identity is EKCalendar.calendarIdentifier / ReminderSnapshot.listIdentifier.
- Display name is the current Apple Reminders list title / ReminderSnapshot.listName.
- A reminder has no exception to this rule: every Apple Reminder belongs to a list.

### Synchronization behavior

- ReminderSnapshot continues to carry both list identifier and list name.
- TaskItem carries both values so scheduling and Dashboard grouping do not depend on a mutable display name.
- Every sync refreshes the Task Type. Moving a reminder to another Apple Reminders list changes its type automatically.
- Renaming a list changes the displayed name without invalidating availability references, because availability stores list identifiers.
- EventKit change notifications and the existing fallback sync trigger this refresh.
- Existing local task metadata (priority, category, duration, difficulty, progress, status, and notes) remains attached by reminder ID.

### Dashboard behavior

- Main tasks are grouped by Apple Reminders list.
- All incomplete tasks remain visible even when their type is not currently eligible.
- Eligibility affects automatic reminder selection, not whether a task can be viewed.

### Focused tests

- Mapping copies list identifier and list name into TaskItem.
- A changed list identifier/name replaces the previous Task Type on sync.
- A list rename preserves identifier-based availability matching.
- All lists are ingested regardless of legacy syncedListIDs.
- TaskCategory remains unchanged and independent.

## Phase 2 — Availability

### Definition

An Availability Block is user-created time in Weekly Calendar during which one or more Task Types may produce automatic main-task reminders.

Each block stores:

- stable ID;
- start and end time;
- one or more Apple Reminders list identifiers;
- recurrence: one date, every day, or weekly on selected weekdays;
- optional recurrence start date;
- optional recurrence end date;
- created and updated timestamps.

### Editing

- The user creates a block by highlighting/dragging a time span in Weekly Calendar.
- The editor allows one or multiple Task Types.
- The user chooses exact time and recurrence.
- Existing blocks can be edited and deleted.
- Overlapping blocks are allowed; the eligible Task Types are the union of all matching blocks.
- A block is not an Apple Calendar event and does not claim that the user is busy.

### Strict reminder routing

- Regular automatic main-task reminders are eligible only when:
  1. current time is inside Schedule Active Hours;
  2. current time is outside DND;
  3. no applicable popup/window gate blocks presentation;
  4. the task's list identifier is included in a currently active Availability Block;
  5. existing task readiness, snooze, plan, ranking, and interval conditions pass.
- If no Availability Block is active, no regular main-task reminder appears.
- A task outside the current type union stays visible in Main but is not automatically presented.
- An overdue regular reminder is evaluated immediately after a matching block begins and the other gates clear.

### Flows not type-gated

- New Task classification remains an ingestion flow and is not filtered by Task Type availability.
- Plan Today remains its own daily activation flow.
- Small To-Dos and Habits are not assigned Apple Reminder Task Types.
- All automatic presentation still obeys Active Hours as stated in the global rules.

### Persistence and migration

- Add Core Data model V4.
- Add an AvailabilityBlockEntity with additive fields only.
- V1/V2/V3 stores must lightweight-migrate to V4 without losing reminders metadata, habits, Small To-Dos, analytics, schedule events, long-term plans, commitments, anchors, or sync operations.
- Existing users begin with no Availability Blocks. Strict mode therefore intentionally produces no regular main-task reminders until the user creates a block; classification and planning remain available.
- The removed synced-list filter is retained only for backward decoding if needed and is ignored for ingestion.

### Focused tests

- One-date, daily, and weekday recurrence match exact boundary times.
- Optional recurrence start/end boundaries are inclusive at the intended occurrence level.
- Multiple selected types and overlapping blocks produce the correct union.
- A renamed list still matches by identifier.
- Strict mode rejects no-block and wrong-type tasks.
- Active Hours, DND, popup blocking, snooze, and availability compose without restarting overdue timing.
- V3 fixture migrates to V4 with existing records intact.

## Phase 3 — Long-Term Anchor integration

### Type

- A Long-Term Task is linked to its original Apple Reminder.
- Its Task Type is inherited from that reminder's current Apple Reminders list.
- The plan stores the stable list identifier and current display name for planning and offline display.
- Sync refreshes the plan type when the source reminder moves or its list is renamed.

### Weekly planning rule

Weekly Planner may schedule an Anchor only when both conditions are true:

1. The entire Anchor interval fits inside an Availability Block containing the Long-Term Task's type.
2. The interval does not conflict with a busy Apple Calendar event.

Schedule Active Hours also bound candidate time. No separate Allow Anchors switch is added.

### Existing anchors

- Availability does not let an Anchor override or interrupt a block for another type.
- When a carrying Availability Block is deleted, shortened, recurred differently, or has the Anchor's type removed, an affected future Anchor becomes needsReplan.
- A source reminder moving to a different list can also invalidate a future Anchor.
- needsReplan Anchors do not produce automatic task popups until replanned.
- Calendar projection and deletion continue through the existing reliable outbox.

### Completion meaning

- A completed Long-Term Task means its linked original Apple Reminder is completed.
- Completing an individual Anchor is not counted as completing another Long-Term Task.

### Focused tests

- Candidate gaps are the intersection of Active Hours, matching Availability Blocks, and Calendar-free time.
- Wrong-type and partially covered gaps are rejected.
- Overlapping matching blocks do not duplicate candidate gaps.
- Availability edits and source-list moves mark affected future Anchors needsReplan.
- needsReplan Anchors do not present.
- Valid Anchors preserve existing reminder/outbox behavior.

## Phase 4 — Small To-Dos

### Reminder behavior

- The popup remains the complete Small To-Dos checklist, not one window per item.
- Reuse the existing quickTodoRemindersEnabled Boolean; do not add a duplicate Boolean.
- Supported intervals remain 30, 60, 90, 120, 180, and 240 minutes.
- The default and legacy migration value become 30 minutes for every user.
- The reminder deadline is an absolute persisted nextReminderAt.
- Dismissing a manually or automatically opened checklist schedules the next deadline from dismissal time.
- Every closing path resets exactly once: in-panel Close, native title-bar close, programmatic close, and close-all.
- Sleep, app downtime, DND, inactive hours, and a blocking popup do not restart an overdue deadline.
- When the list is overdue, it appears on the next scheduler check after Active Hours, DND, and blocking-popup gates allow it.
- Disable reminders or remove/complete every pending item: clear the deadline.
- Re-enable reminders or add/reopen a pending item: create a fresh deadline.

### UI

- Move the Small To-Do reminder toggle and interval picker from Schedule Settings into the Small To-Dos panel.
- Manual access always remains available when automatic reminders are disabled.
- The existing Apple Calendar projection behavior is unchanged.

### Focused tests

- New settings and legacy settings decode to 30 minutes.
- All six values produce exact deadlines.
- Deadline survives scheduler recreation, relaunch, and sleep/wake.
- All close paths invoke the reschedule callback once.
- Empty/completed/disabled states clear the deadline; add/reopen/re-enable creates one.
- Active Hours, ordinary/overnight DND, visible checklist, and blocking popup defer without replacing the overdue deadline.

## Phase 5 — Achievements

### Source data

- Reuse BehaviorAnalyticsStore and its Core Data behavior events.
- Main-task completions and Small To-Do completions combine for the task-count milestone.
- A main task completed directly in Apple Reminders counts toward task quantity.
- External completion does not invent focused time.
- Focused hours count only active Mini Progress timer seconds; paused, sleeping, and closed-app time remains excluded.
- Long-term completion is based on the linked original Apple Reminder.

### Major milestone sequences

- Tasks + Small To-Dos: 1, 5, 10, 25, 50, 100, then every 50.
- Focused work hours: 1, 5, 10, 25, 50, 100, then every 50.
- Long-term tasks: 1, 5, 10, then every 5.

### Light celebrations

Record and show:

- Today Plan completed;
- Small To-Dos cleared;
- 60-minute focus session;
- 90-minute focus session;
- weekly Anchor goal completed.

Light celebrations are stored in Achievements but do not occupy the three Main summary cards.

### Delivery and deduplication

- Every milestone has a stable dedupe ID and is announced once across relaunches.
- Achievement history is durable.
- On first enable/upgrade, baseline current totals and treat already-passed milestones as claimed. Do not flood the user with historical popups.
- The next future milestone is shown after baselining.
- If one action crosses multiple thresholds, present one combined celebration.
- Respect the existing celebration-enabled setting.
- A user-triggered completion celebration appears immediately, even outside Active Hours.
- Major milestones use the stronger existing celebration effect; light celebrations use restrained feedback.

### Focused tests

- Every sequence returns the correct next milestone before and after 100.
- Combined task totals dedupe main, external, and Small To-Do events.
- Active seconds sum correctly and exclude missing/paused time.
- Long-term count follows source Reminder completion, not Anchor count.
- First-run baseline claims previous thresholds without popup.
- Relaunch does not repeat a milestone.
- Multiple thresholds crossed in one action combine into one presentation.
- Every light celebration records once per natural occurrence.

## Phase 6 — Dashboard

### Navigation

Top-level sections:

1. Main
2. Achievements
3. Reports
4. Settings

Do not add a separate top-level Task Types section.

### Main layout

- Current Availability and Today's Blocks are side-by-side in one row.
- The three achievement summary cards are side-by-side in one row:
  - Tasks + Small To-Dos: current total and next celebration;
  - Focused work: current hours and next celebration;
  - Long-term tasks: current total and next celebration.
- The section is named Main, not Today, because it shows all incomplete tasks.
- Tasks are grouped by Apple Reminders list/Task Type.
- Every group can expand to show every task. Counts such as 8 tasks must never be paired with only three unexplained visible tasks.
- Current eligibility is labeled but does not hide ineligible tasks.

### Achievements layout

- Major milestones earned are displayed as horizontal card grids where space permits.
- Light celebration history is displayed as horizontal card grids where space permits.
- Narrow windows may responsively stack cards.
- Do not repeat next-milestone progress/ratio cards here; those belong only in Main.

### Existing sections

- Existing seven-day behavior reports move under Reports without losing behavior.
- Existing settings remain under Settings.
- Weekly Calendar remains accessible from the Dashboard.
- UI controls must have real actions, keyboard accessibility, and usable light/dark appearance.

### Focused tests

- Main groups all incomplete tasks by stable list ID and displays full counts.
- Eligibility labeling does not filter the underlying visible group.
- Summary values and next thresholds are correct.
- Dashboard tabs select the expected section.
- Existing Reports and Settings remain reachable.
- Compact-width layout stacks without clipping; normal dashboard width uses the approved side-by-side rows.

## Explicitly cancelled or rejected

- Anniversary mode and preset holidays/anniversaries: cancelled; do not implement.
- Separate Allow Anchors availability toggle: rejected; type match plus Calendar-free time is sufficient.
- A duplicate Small To-Do recurrence Boolean: rejected; reuse quickTodoRemindersEnabled.
- Replacing TaskCategory with Task Type: rejected; both properties coexist.
- Filtering ingestion with syncedListIDs: rejected; always read all lists.
- Hiding ineligible tasks from Main: rejected.
- Treating each Anchor as a completed long-term project: rejected.
- Counting estimated duration or external Reminder completion as focused hours: rejected.
- Repeating Main next-achievement cards inside Achievements: rejected.
- A separate Task Types top-level Dashboard section: rejected.
- Login streaks or guilt-based celebrations: not included.

## End-to-end acceptance scenarios

1. Move a School reminder to Work in Apple Reminders. After sync it appears under Work, only Work blocks allow its automatic popup, and any incompatible future Anchor becomes needsReplan.
2. Rename Work without changing its list identifier. Tasks, blocks, and Anchors continue matching while the new name appears everywhere.
3. Create overlapping School and Work blocks. Both types are eligible in the overlap; Life remains visible but cannot pop automatically.
4. Let a reminder become due during DND or outside Active Hours. It remains overdue and is evaluated immediately after a matching Availability Block and all presentation gates allow it.
5. Plan a long-term School task. Weekly Planner uses only matching School availability that is also Calendar-free and inside Active Hours.
6. Delete the Availability Block carrying a future Anchor. The Anchor becomes needsReplan, stops presenting, and remains available for replanning.
7. Dismiss Small To-Dos, sleep past its 30-minute deadline, then wake during Active Hours. The full checklist appears on the next scheduler check if no DND/blocker applies.
8. Complete a main task and a Small To-Do so the combined total reaches a milestone. One durable celebration is recorded and it does not repeat after relaunch.
9. Complete a linked long-term Apple Reminder. Long-term count advances once; completing its Anchors alone does not advance that count.
10. Open Main at normal dashboard width. Availability panels share one row, three achievement summaries share one row, and all tasks can be expanded by type. Open Achievements and see earned items arranged in horizontal card grids without duplicate next-progress cards.

## Delivery gate

- Complete all six source phases in this Codex task.
- Add focused tests during each phase.
- Run the complete available Swift test suite and source type-check.
- If the local Xcode license prevents XCTest, report that exact blocker and still run the strongest available non-packaging checks.
- Do not build, package, replace, relaunch, or inspect /Applications/TaskReminder.app.
- Hand off explicit Xcode validation steps and wait for user feedback before any packaging request.
