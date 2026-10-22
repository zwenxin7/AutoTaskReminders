# Shared design components

## DashboardNavigation
- Source: Dashboard/DashboardView.swift
- Category: layout
- Description: Main/Achievements/Settings segmented header.
- Props: selection.
- Hardcoded: native system typography and navigation labels.

## TaskListCard
- Source: Dashboard/DashboardView.swift
- Category: layout
- Description: Reminders list name and color, expandable task cards.
- Props: group, eligibility.
- Hardcoded: drag handle and color picker.

## DeadlineColumn
- Source: Dashboard/DeadlineColumnView.swift
- Category: layout
- Description: Right side task deadline summary.
- Props: visible.
- Hardcoded: title and date group labels.

## Badge / PrimaryButtonStyle / SecondaryButtonStyle
- Source: Popup/Badge.swift; Extensions/StyleGuide.swift
- Category: basic
- Description: List-themed small labels and rounded native action buttons.
- Props: text, color.
- Hardcoded: native font and spacing.
