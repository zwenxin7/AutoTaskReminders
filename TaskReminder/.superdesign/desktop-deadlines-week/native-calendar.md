# Native edge Calendar

The Calendar tab is now implemented in Swift source. The browser prototype remains an illustrative fixture; it is not the native app and does not read or write EventKit.

## Data and actions

`Dashboard/EdgeCalendarView.swift` places a single-day Calendar beside the default Deadlines tab in the existing passive drawer. It observes ReminderSyncEngine, DailyPlanManager, LongTermStore and ListThemeStore. Calendar event reads use the existing QuickTodoCalendarSyncService and the same selected calendar IDs as the main Calendar. No calendars are silently selected and no schedule or event is copied into another store. An isolated browse feed rejects cancelled/outdated requests and leaves the scheduler's calendar context and the main Calendar's viewed date untouched.

The day combines local recurring events and exceptions, external events, confirmed long-term anchors, independent planned task blocks and incomplete task deadlines. Owned EventKit projections are excluded to avoid duplicates. Cross-midnight intervals are clipped; DST days have 23 or 25 actual hour rows so repeated-hour events remain distinct. Date-only deadlines appear in the all-day strip; timed deadlines remain point milestones. All-day overflow initially shows two rows. Normal overlaps use parallel columns; groups too dense for readable columns open an in-panel list with every item reachable.

Start resolves the latest task and exact planned block/anchor before calling the existing TaskScheduler and reminder popup/timer owner. Deleted, completed, invalidated and unavailable sessions fail visibly. An already open task session prevents starting a different block through this surface, preserving its running timer and drafts. Close that existing session before starting the selected block. Explicit anchor starts no longer mark an unrelated daily plan block as started.

## Navigation and lifecycle

The time axis uses a native NSScrollView. Horizontal input follows the gesture, commits at a width-dependent threshold and remains locked through the finger gesture and momentum. Short or cancelled gestures return to the current day; phase-less wheel streams release after a quiet gap. Vertical scrolling stays native. No global mouse/keyboard monitor or app activation was added. Previous/Next/Today, arrow keys and accessible item controls provide alternatives; Escape closes details before the drawer. Day and vertical position survive tab switches/reopening. Today returns to 08:00; calendar-date arithmetic preserves explicit browsing over midnight while a today view follows the new day.

The existing per-screen passive window, screen-edge hit area, hover dismissal and Space/sleep lifecycle remain in place. Hiding the drawer cancels a pending day transition. Reduced Motion disables the automatic slide; Reduce Transparency retains the existing solid surface fallback. Healthy sync feedback remains out of the persistent workspace; loading, permission failures, stale-feed errors and task-action failures remain visible with retry/recovery through the existing lifecycle path.

## Source verification and Xcode handoff

Tests are in `Tests/EdgeCalendarTests.swift` and `Tests/EdgeCalendarJourneyTests.swift` at the package root. They check combined source identities, recurring/overnight/all-day membership, DST hours, overlap layout, feed races and permission clearing, exact block handoff, an existing session guard, native event phase/momentum handling, actual UI tab/date/detail/all-day/overlap actions, keyboard/Escape routing, direct gesture preview, close cancellation and scroll restoration. A native passive-hover window test confirms that showing Calendar does not make the drawer key or change the foreground process, and that Space-change/stop recovery does not reopen it. Native fixtures are rendered at 248/320 pt in light/dark appearances. Existing EdgeDeadline and FocusTimer coverage is retained. The focused set passes 42/42 tests.

Run from the package/source checkout with Xcode's toolchain:

```sh
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcrun swift test --disable-sandbox --filter 'EdgeCalendar|EdgeDeadline|FocusTimer'
```

The initial full source run executed 409 tests: two skipped and two failed. The failures are `WorkspaceAppearanceTests.testCalendarDayAndWeekRetainTaskSchedulingControls` and `WorkspaceAppearanceTests.testDashboardDetailsAndNavigationRemainReachableInBothAppearances`, both unable to find expected task-row accessibility identifiers even though the tasks render. These exact two failures reproduce independently in an isolated, unchanged `73f6484` checkpoint; they are not a clean full-suite pass. The final regression executes 408 tests with two skipped and zero failures, excluding those two baseline failures and the two previously documented foreground-application preconditions (`testOpeningTimerAndTaskSelectorPreservesForegroundApplication`, `testQuickTodosDoNotActivateApplicationOnShowOrRaise`). Their manual UI/focus checks remain necessary. After the final scroll-cache adjustment, the 42 focused Calendar/Deadlines/timer tests pass again, including scroll restoration and Today's reset.

Before packaging, use Xcode to check the actual trackpad/Magic Mouse direction and momentum, background-app keyboard focus, full-screen/half-screen and multiple-display hover behavior; grant Calendar access and confirm selected real events, recurring exceptions and external edits refresh; start the second of two real planned blocks and verify its full scheduled duration in the existing popup. Test calendar permission loss/recovery and a task whose popup is already running. Source test results and fixture renders do not establish these device/account checks. No app bundle, installation or account data was modified for this implementation.
