# TaskReminder ordered steps

Native macOS SwiftUI productivity app. Retain system typography, light/dark system surfaces, compact information density, current segmented navigation, two-column Reminders-list board and right deadline column. Colors and spacing are defined in init/theme.md. No marketing-page styling or invented sidebar.

Feature: one parent and ordered child tasks. Parent has overall deadline, priority, category and availability; children inherit these defaults, can set their own duration and optional due date. One parent occupies one daily-plan slot. One popup stream per parent. Show parent title and next unfinished step in popup and focus mini window. Preferred ordering allows the user to pick a later step. Completion counts and manually recorded overall progress remain distinct. All steps completed requires parent confirmation. Standalone small to-dos remain separate.

Views: Dashboard, Add/Attach steps, Daily Plan, Reminder popup (focused step and checklist variants), Focus mini window, Calendar, Apple Reminders/sync, Completion/recovery. Include add multiline, attach existing reminder, reorder, detach, inherited classification, snooze whole parent, choose step, complete child, finish parent, offline pending/failed states, retry, conflict resolution, and parent deletion recovery.

External boundary: EventKit has no public hierarchy field in checked SDK. Installed Reminders.sdef declares container list/reminder read-only: candidate native import bridge only, unverified. App-managed grouping uses ordinary Apple reminders and managed notes metadata; native Reminders nesting/order write unsupported through these interfaces. Never represent mock sync controls as real Apple changes. All sample data is fictional.
