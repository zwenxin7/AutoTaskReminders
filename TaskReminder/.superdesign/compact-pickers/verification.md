# Compact picker prototype · 2026-10-19

Prototype only. No Swift source, installed app, preferences or real task data were changed. The prototype reads no external resources. AGENTS.md now explicitly requires content-sized picker columns and close value/unit spacing for all related pickers.

## Design

- Duration / lead time: 214 × 148 → 144 × 88, approximately 60% less area.
- Time: 108 × 88. Date: 184 × 88. Cycle count: 86 × 88.
- Three visible rows; 26px row spacing, 28px selection strip, 34px numeric columns. Dates allow extra width for month and year.
- Existing 340 × 320 timer window remains the implementation boundary. Hover overlays may cover neighboring controls temporarily; they do not resize the window.
- Hover waits 300ms and does not mutate values. Scroll adjusts in place. Click or Enter opens exact native input. Escape cancels exact input. Keyboard arrows adjust the focused component.
- Drag previews track pointer position continuously, commit on release and reset on cancellation.
- Right-hand expanded specimens are review aids, not an additional app interface.

## Source rollout after prototype feedback

The shared components are in Components/HoverWheelPicker.swift: CompactHoverDurationWheel, CompactHoverTimeWheel, CompactHoverDateWheel, CompactHoverWheelPicker and ContinuousIntegerWheelColumn. Apply common density changes there rather than patching every screen independently. Generic text options must retain enough width for their full labels.

Callers cover MiniProgressView, TaskAlertView, SummaryPopupView, TaskFormView, HabitFormView, DueDateEditor, DailyPlanView, DashboardView, DeadlineColumnView, WeeklyCalendarView and schedule/general/habit settings. Work / break duration overlays remain aligned inward at the timer window edges.

## Verification

`node .superdesign/compact-pickers/verify.cjs` uses local Playwright and fictional values. It verifies hover stability, wheel and keyboard changes, exact editing, Escape, bounds, leap-day clamping, drag cancellation, measured popup sizes and layout at 320, 390, 740 and 960px. Dark and light screenshots are inspected locally. Swift tests are not applicable to this HTML-only prototype.

Superdesign preflight could not reach the configured npm registry (ENOTFOUND); no canvas upload or remote update was performed. The previous Pomodoro draft remains unchanged.
