# Smart Later prototype

Interactive proposal, November 29, 2026. Open `prototype.html` directly. It uses sample data and no network. The Mac app now includes this flow; the native notes below describe the differences.

## Change to the reminder popup

`Shuffle · Snooze [15 min] · Replan` becomes `Shuffle · [Later · 4:15 PM | ⌄]`. Everything else in the popup stays. The button shows the time before the click, so clicking confirms it.

- **Later** saves popup edits, adds a session (or moves only the selected one) and closes the popup. The deadline stays the same.
- **⌄** offers other free times, a custom time and the existing short delay. Custom times can overlap events.
- **Confirmation** appears above the desktop companion for 8 seconds with Undo and Change. It stays open while hovered, focused or being edited. Undo restores the original session, even after Change, and keeps saved edits.
- **At the planned time**, the reminder returns. Start uses the session's full length.
- **After a missed session**, the reminder waits for a free moment, then suggests another time. Nothing moves without a click.
- **If only part fits**, the button shows the shorter length. **If nothing fits**, Later opens the options and schedules nothing.
- **If saving fails**, the current session stays where it is. Saving popup edits and the new time must succeed or fail together.

## Sample scheduling rules

Pick the first gap that fits the full duration: at least 30 minutes away, on a 15-minute mark, 5 minutes clear of events and plans, outside quiet hours (10 PM to 8 AM here) and before the deadline. Search up to 7 days. Overdue tasks and tasks without a deadline use the 7-day limit. Availability is not required. Offer one time per gap.

## Native implementation

- `SmartLaterRules` finds times, `SmartLaterCoordinator` reads the calendar and saves changes, and `SmartLaterViews` and `LaterConfirmation` provide the interface.
- Active Hours and DND limit suggestions. If Active Hours covers the whole day, suggestions stay between 8 AM and 10 PM. Custom times can be outside these hours.
- Suggestions use the calendars shown in TaskReminder, or every calendar if none are selected. All-day and free events do not block time. If the calendar cannot be checked, no time is suggested.
- Plans use `UserDefaults` and edits use Core Data. The plan is saved first, all edits are saved in one Core Data transaction, and a failed save restores the previous plan. A crash between the two saves could keep the new time without the edits.
- Other regular task reminders pause for 5 minutes after Later or a short delay. Planned reminders, new-task review and chosen delays do not wait for this pause.
- Long-term session reminders keep Snooze because moving them affects weekly goals and Calendar sync.

## Questions before native work (historical)

- `LongTermCoordinator.candidateGaps` requires availability, so general scheduling needs to use `CalendarAvailabilityCalculator` with quiet hours and without that requirement.
- Planned blocks go through `DailyPlanManager.editCalendarBlock`. Popup edits are saved separately today, so saving both together needs design work.
- Recheck the calendar on click. If the displayed time is gone, show a new time and require another click. The prototype updates the button when the sample calendar changes, but does not simulate a change during the click.
- Short delays currently pause all regular task reminders. The proposal pauses only the selected task.
- Decide whether optional list availability should limit suggestions, and whether the 30-minute, 5-minute, 8-second and 7-day values feel right.
- Native focus, VoiceOver, panel placement, multiple displays and full-screen Spaces still need testing in Xcode.

## Checks

`PLAYWRIGHT=/path/to/playwright node verify.cjs` covers 13 user paths, plus all five situations at 1240, 800, 640 and 390 px in light and dark. Set `SHOTS=/output/folder` for screenshots. Deadline, difficulty and priority are display-only here and remain editable in the app.
