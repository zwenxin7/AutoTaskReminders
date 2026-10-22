# Compact picker implementation · 2026-10-19

Implemented in SwiftUI after prototype approval. Shared field/overlay behavior lives in Components/HoverWheelPicker.swift; all four picker types reuse it across 46 application-source call sites. No App bundle was created or installed.

## Coverage inventory

| Category | Shared implementation | Covered flows |
| --- | --- | --- |
| Durations / lead time | CompactHoverDurationWheel | Work and break; reminder lead time; Small To-Dos interval; minimum valid focus |
| Discrete values | CompactHoverWheelPicker | Task/habit estimates, difficulty, counts, cycles, reminder intervals, snooze, days before deadline, range length, Apple Calendar alert |
| Time of day | CompactHoverTimeWheel | Reminder time, habit times, schedule settings, availability, schedule events, planned task start, deadline cutoff |
| Date | CompactHoverDateWheel | Goal target/review date, availability/recurrence, schedule events, custom deadline ranges |

Additional independent controls were migrated in Components/DailyPlanCalendar.swift, Popup/DailyPlanView.swift, Dashboard/DeadlineColumnView.swift, Dashboard/DashboardView.swift and WeeklyCalendar/WeeklyCalendarView.swift. There are no standalone DatePicker or Stepper calls left in the Swift source. Calendar grids and existing precise timer-settings fields remain appropriate alternate interactions.

The shared implementation also reaches TaskFormView, TaskAlertView, SummaryPopupView, HabitFormView, DueDateEditor, MiniProgressView, QuickTodoListView, GeneralSettingsView, HabitSettingsView and ScheduleSettingsView. Per-screen fixed hover widths were removed; generic option labels now determine their popup width. Mini timer cycles use a compact × label and an 86pt field.

## Resulting behavior

- Field height 28pt, popup height 88pt, 26pt row spacing, three visible rows with two offscreen buffers.
- Duration popup 144pt wide, time 108pt, date 184pt. Localized month labels can increase date width; generic labels retain enough width to avoid truncation (minimum 86pt).
- Overlay borders remain solid; only the wheel rows fade at the edges. Smaller shadows and 9pt corners match the prototype.
- Date overlays align to the trailing edge so narrow deadline popovers keep the entire wheel inside their window. Work/break overlays retain their existing inward alignment.
- Hover alone changes no bound value. Custom deadline range activation now happens on an actual adjustment or precise commit, rather than on hover expansion.
- Scroll and keyboard arrows adjust values. Clicking a field or wheel opens an inline precise editor. Return commits a valid value; Escape cancels. Invalid input cannot be saved. Date input uses YYYY-MM-DD; time uses 24-hour HH:mm.
- Drag coordinates use the window, previews follow continuously without writes, and release snaps to the row. Moving outside the small popup while dragging keeps it mounted until release/cancellation. Escape, loss of focus and removal reset cancelled previews; a release after cancellation cannot reopen the editor. First clicks work in inactive windows.
- Discrete option lists retain their allowed values, including 15-minute planned-duration increments. Exact dates preserve existing time and reject nonexistent days. Date cutoffs retain their previous minimum-date restriction.
- Existing timer settings callbacks still apply changed durations to the next phase. No scheduling, availability or manual-plan rules were modified.

## Validation

- Full Swift package compiled with the Xcode toolchain.
- 62 tests passed across DueDateEditorTests, FocusTimerTests, DailyCalendarPlanTests, DeadlineColumnTests, DashboardTaskEditTests and TaskFormProgressionTests (the selected filter also included legacy suites without XCTest cases).
- Added focused exact-time, exact-date, allowed-option and continuous-position regressions to Tests/DueDateEditorTests.swift; adjusted scroll expectations for the shorter row spacing.
- `bash .superdesign/compact-pickers/verify-native.sh` compiles only the shared picker source with stub colors and fictional values. It verifies all four native views mount, keyboard changes bindings, clicking enables precise input, Return commits, dragging saves only on release and Escape cancels/dismisses. It briefly displays a test window and does not load the app or its stores.
- Manual Xcode follow-up: check hover/scroll/precise editing in the timer, task and habit forms, settings, planning, goal editor, calendar events and deadline ranges; confirm long labels fit and work/break changes preserve the current countdown.

Source updated; installed app unchanged.
