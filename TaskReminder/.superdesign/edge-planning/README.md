# Edge panel planning prototype

Interactive proposal, November 29, 2026. Open `prototype.html` directly. It uses sample data and no network. The approved design is now in the Mac app's source. [Mac app](#mac-app) lists the differences and what still needs checking.

## Proposed change

Point at a task in the left edge panel to see its next free time beside Start. Click the time to plan the task. The panel stays open so you can plan another.

- **Undo and Change** replace the summary at the bottom, so planning doesn't move the rows. The bottom bar is 36 px high instead of 28. They stay until the next change or until the panel closes. Undo covers only the last change.
- **Change** opens inside the panel because a separate popover could make the panel close. Leaving the panel doesn't close it while these choices are open.
- **Planned tasks** show their time. Click it to move or remove that session. Adding another session is a separate choice. A planned step also appears on its big task.
- **Double-clicking** plans once and doesn't open Change.
- **Other tasks** opens on hover and lists tasks with no deadline or one more than 6 days away.
- **Days opened by hovering stay open until the panel closes.** In the current app they close when the pointer leaves, which can move the next row just before a click. Opening a day still moves the days below it once.
- **The calendar is checked again on click.** If the time is taken, nothing is saved and a new time appears. If nothing fits or the calendar can't be checked, the button says "Choose time…".
- **If saving fails**, nothing changes.

Suggestions use the rules in `SmartLaterRules`. The sample uses 8 AM to 10 PM as its Active Hours and has no other Do Not Disturb periods.

## Choices kept in the approved version

1. Suggested times appear only on hover or keyboard focus. This keeps the list quiet, but you can't compare times across tasks.
2. Shorter sessions show their length, such as `+ 45 min · 4:15 PM`. This leaves little room for the task name, so the full name appears in a tooltip.
3. Planning a big task reserves time for the whole task, as in Calendar, up to 4 hours per session.

## Mac app

`EdgePlanningModel` finds, saves and undoes plans through `SmartLaterCoordinator`. `EdgePlanningViews` has the controls, and `EdgeDeadlinesContent` is the layout shared by the app and its tests. `EdgeDeadlinesWindowController` manages opening, closing and focus. After each change, the panel calls `TaskScheduler.evaluateNow()`, as Calendar does, to update the reminder timer.

Differences from the prototype:

- If the app would still ask about a missed session, planning the task moves that session and keeps its length. Undo restores the session and the follow-up.
- Undoing Remove restores the exact session, including whether its reminder was already shown.
- Clicking the time of a started or long-term session offers another session. That session can't be moved from the panel.
- With VoiceOver, using the plan button on a row that isn't hovered or focused opens the time choices. It never saves a time the user hasn't heard.
- Rows with a late label or a due time use a short planned time, such as `✓ Tue`. Hover to see the full time.
- Other tasks opens after 0.16 seconds. It leaves out steps, which can be planned through their big task or in Calendar.
- The panel doesn't ask for Calendar access.
- Clicks in Deadlines don't take keyboard focus. Time choices do, so Escape and typing work. Clicks in Calendar still take focus for the arrow keys.

`Tests/EdgePlanningTests.swift` uses isolated storage to cover saving, errors, missed sessions, Undo, holding the panel open, and layouts at 248 pt in light mode and 280 pt in dark mode. It also sends simulated hover and click events to the panel's real view class, `EdgeDeadlineHostingView`, in a test window. That class must pass SwiftUI's enter and exit events to `super`, or `onHover` never runs. It must not pass on events from its own tracking area, because a second enter event can leave a row hovered. Set `TASKREMINDER_UI_OUTPUT` for screenshots.

Still to check in Xcode, with real data:

1. While typing in another app, plan several tasks. Typing should continue there, and the panel should close when the pointer leaves.
2. Open the time choices and move the pointer out. The panel should stay open. Press Escape, or click another app, to close them.
3. Scroll and type the date and time. Check that the pickers aren't cut off.
4. Plan a task a short time ahead and check that its reminder appears on time. Check that the session also appears in Calendar and on iPhone.
5. Check VoiceOver, Full Keyboard Access, Reduce Motion, multiple displays and full-screen Spaces.
6. Turn off Calendar access. No times should be suggested, and choosing a time should still work.

## Prototype checks

`PLAYWRIGHT=/path/to/playwright node verify.cjs` covers 18 user paths, plus planning and Change at 1240, 800 and 390 px in light and dark. Set `SHOTS=/output/folder` for screenshots, or `CHANNEL=chrome` to use installed Chrome. These checks cover the prototype, not the Mac app.
