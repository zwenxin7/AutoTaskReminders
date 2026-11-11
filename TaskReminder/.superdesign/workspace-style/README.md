# Native workspace appearance

Dashboard, Small To-Dos and Calendar now use the approved screen-edge Deadlines visual direction. The checkpoint is clean tracked HEAD `ba0dec8`; existing ZIP and Xcode user files remain untracked and untouched. This is a source-only change. No cloud source export, installed-app replacement or real-task mutation is part of the change.

## Shared appearance

`Extensions/WorkspaceAppearance.swift` supplies a scoped environment, material surfaces, fine separators, adaptive typography and compact toolbar controls. The scope is applied at the three workspace roots; reminder and focus popups retain their existing styling. `ListThemeSurface` keeps the same list identities and accent colors, while workspace cards use quiet neutral outlines and softer list tints. The surface structure and task IDs are unchanged, preserving drafts, open details and drag targets.

Use 16 pt semibold window titles, regular 13 pt task text (11.5 pt in time blocks), 11 pt secondary text, 12 pt controls, fine 0.5 pt borders and restrained blue selected states. Count numerals use a light weight. Main windows use native material with transparent AppKit backing; toolbar surfaces use a slightly stronger material. Reduce Transparency falls back to solid system colors, while Reduce Motion suppresses workspace button transitions. System text colors and stronger shared-card borders support increased contrast.

## Scope inventory

- Dashboard: navigation, toolbar, loading/error surfaces, task-type lists, task detail expansion, shared Deadlines column, Settings tab, Achievements overview, milestone/record surfaces and focus report. Priority maps, list color selection and semantic error/success colors retain their meanings.
- Small To-Dos: compact header and close affordance, material panel, add input/button, reminder switch and interval wheel, regular-weight editable rows, shared row separators, completed and empty states. Store injection exists only to exercise the real view against an isolated in-memory store in tests; production still defaults to the shared store.
- Calendar: Day and Week share the window/toolbar/sidebar style; day selection and date typography are quieter. Task, local-event, external-event and long-term blocks retain their own identities and actions. Local events use a subtle tint and colored edge instead of a saturated white-on-color surface. Resize grips use system text contrast so they remain visible on the lighter cards. The date caption and chevron share one button label.
- Shared descendants: existing primary/secondary/ghost/danger styles and themed card surfaces adapt only within these three workspaces. Native date pickers, switches, menus, precise editors and semantic priority/repeat-day controls remain native rather than gaining custom replacements. Independent reminder, timer, classification, Watch and edge-entry flows are not redesigned by this scope.

## Verification

`WorkspaceAppearanceTests` renders the actual SwiftUI roots with fictional tasks, checks Dashboard detail/tab actions, Small To-Dos text input/add/complete/delete, and Calendar Day/Week scheduling entry points in both appearances. Captures are generated only when `TASKREMINDER_UI_OUTPUT` is set. The test stack is in memory and temporary Calendar defaults are removed afterward. Existing Calendar planning journey tests cover scheduling, independent blocks, precise time editing, Undo and visible subtask actions.

Xcode acceptance: compare real material over other apps in light/dark modes; check Reduce Transparency, Reduce Motion and increased contrast; test Dashboard list dragging, task drafts/Save, color selection, deadline wheel adjustment and collapsed/expanded states. In Small To-Dos, type/rename/complete/reopen/delete, adjust the interval by hovering/scrolling and verify sync/error states. In Calendar Day/Week, search a long title, schedule via drag and the visible button, move/resize a block continuously, adjust a visible time by wheel, use precise editing and Undo, open availability/events and confirm synced changes. Source tests and offscreen images do not verify physical pointer feel, live synchronization or material blending in the user's Xcode session.
