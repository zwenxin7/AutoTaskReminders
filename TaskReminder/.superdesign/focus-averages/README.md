# Focus averages

Interactive proposal, November 30, 2026. Open `prototype.html` directly. It uses no network. **Not built in the app.**

The latest 7 days use rounded totals from the user's Achievements screenshot. Earlier history and task names are made up. The Deadlines panel isn't shown.

## Average rules

The user asked for averages to leave out days with no work. The other rules here are proposals.

- **Daily average:** total focus on counted days ÷ number of counted days.
- **Counted day:** a day whose total focus rounds to at least 1 minute, using the same rounding as the app's labels. A day shown as `0m` or `<1m` doesn't count. In the screenshot, Nov 25 appears to be one of these. Counting it would change the average from 2h 4m over 3 days to 1h 33m over 4 days. The app's current average divides by all 7 days and shows 53m.
- **Weekly average:** total focus in counted weeks ÷ number of counted weeks. A week counts if it has at least one counted day. Totals for partly worked weeks aren't scaled up, so a holiday during a week can still lower this average. Weeks also shows the daily average, which leaves out those days.
- **Dates:** as now, the chart uses the last 7 finished days or weeks. Today and this week aren't included until they end. The arrows move 7 days or weeks at a time.
- **Total focus:** includes everything, even amounts under a minute.
- **Comparison:** compares the average with the previous 7 days or weeks. It is hidden if either period has no average.
- **No counted days:** shows "No focus" without an average line.

Days without recorded focus don't count, whatever the reason. The app can't tell a holiday from a day when recording was off.

## Graph

It follows Screen Time's weekly graph:

- The average is the main number, with the change from the previous period beside it.
- Bars are stacked and use Reminders list colors. Hour labels are on the right, with a dashed green `avg` line.
- Days that don't count keep their place, with a dimmer label.
- Hovering over a bar or moving keyboard focus to it shows its details.
- Clicking a bar dims the others and shows its total, Task Types and tasks. Click it again, press Escape or choose Show average to go back.

Changes from the current chart:

- Hovering shows a bar's total and Task Types. Selecting its Task Type table or task list now takes a click. This keeps the average as the main number when nothing is selected.
- With nothing selected, the task list covers all 7 days or weeks.
- Days uses weekday names instead of dates. Dates are still in the header and hover details.
- Choosing a Task Type still highlights it and filters the task list. The average still covers all focus.

## No hourly graph

Screen Time also has an hourly graph for each day. Focus records keep only when focus was recorded and how long it lasted, not the start, end or pauses of each stretch. An accurate hourly graph would need new records going forward, and past days couldn't be filled in accurately.
