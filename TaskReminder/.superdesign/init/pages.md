# SwiftUI dependency trees

All local views share one Swift module; imports are system frameworks rather than file imports.

## Dashboard
Dashboard/DashboardView.swift
- DashboardNavigation (same file)
- MainDashboardView (same file)
  - DashboardInformationCard / AchievementStatCard (same file)
  - DashboardListBoard / DashboardTaskListCard / DashboardTaskRow (same file)
    - Popup/ProgressNotesHistoryView.swift
    - Popup/DueDateEditor.swift
    - Components/HoverWheelPicker.swift
    - Components/ListColorPicker.swift
    - Extensions/ListThemeStore.swift
    - Extensions/Color+Theme.swift
    - Extensions/StyleGuide.swift
- Dashboard/DeadlineColumnView.swift
- Dashboard/DashboardSettingsView.swift

## Daily plan
Popup/DailyPlanView.swift
- DailyPlanTaskRow (same file)
- Extensions/StyleGuide.swift
- Extensions/ListThemeStore.swift
- Models/TaskItem.swift
- Models/LongTermModels.swift

## Reminder
Popup/TaskAlertView.swift
- Popup/Badge.swift
- Popup/ProgressNotesHistoryView.swift
- Popup/DueDateEditor.swift
- Components/HoverWheelPicker.swift
- Extensions/StyleGuide.swift
- Extensions/ListThemeStore.swift
- Models/TaskItem.swift

## Focus
Popup/MiniProgressView.swift
- Popup/MiniProgressPetView.swift
- Extensions/StyleGuide.swift
- Extensions/ListThemeStore.swift
- Models/TaskItem.swift
- Models/LongTermModels.swift

## Data boundary for new hierarchy
Models/TaskItem.swift → Reminders/ReminderSyncEngine.swift → Reminders/ReminderStore.swift → EventKit
Engine/TaskScheduler.swift → Engine/TaskRanker.swift / Engine/DailyPlanManager.swift
CoreData/SyncOperationTypes.swift → Engine/ExternalSyncReconciler.swift
