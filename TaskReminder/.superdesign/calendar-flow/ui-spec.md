# Approved scope for exploration

User request: “2，3，4，6做出来效果prototype让我看，5直接改。1先别动”.

- 2: Live task-drop preview shows target day and time interval, follows the pointer, scrolls near the vertical edges, and commits on release. Escape cancels. Existing sessions support moving, resizing, precise editing and Undo. Scheduling the same task again creates another independent session.
- 3: One compact task sidebar replaces nested list cards. Keep search, task expansion and explicit Save, priority on demand, progress, notes, deadline and duration editing, and a visible precise scheduling action. Show this week's total planned minutes and independent session count without treating a planned task as unavailable for another session.
- 4: A single range selector follows the visible calendar week by default and retains 3/5-day and custom cutoff alternatives. Search reaches every task regardless of date. Overdue and later tasks remain reachable.
- 6: Constrain toolbar icon menus, retain calendar navigation and Day/Week, use a compact all-day strip with access to overflow, and preserve sidebar visibility, calendar visibility and new-item actions. Routine instructions live in hover/accessibility help; hide healthy status and idle feedback.
- 5, native source only: Subdue availability fill/label, hide idle resize handles, reveal them on hover/selection, and clarify editing with a tooltip and accessibility description. Keep whole-region single-click editing, move and edge resize gestures. No scheduling policy change.
- 1: Keep the existing 300 ms hover-to-select behavior for 3/5-day filtering. The native DeadlinePanel implementation is untouched; the prototype preserves the behavior in its range menu.

This browser prototype uses fixed sample dates in November 2026 and in-memory state. Reload resets it. It does not edit Reminders, calendars, app preferences or installed application state. It illustrates the requested planning interactions, not full EventKit sync, reminder delivery or native SwiftUI performance. Long-term suggestions are illustrative and require confirmation.

Native owners inspected locally: WeeklyCalendar/WeeklyCalendarView.swift, WeeklyCalendar/CalendarWorkspace.swift, Dashboard/DeadlineColumnView.swift and Dashboard/DashboardView.swift. Only newly authored prototype HTML is imported to Superdesign. Do not export Swift source as context without the user's explicit authorization.
