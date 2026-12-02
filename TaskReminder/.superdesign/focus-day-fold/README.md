# Focus day fold

Interactive prototype, December 2, 2026. Open `prototype.html` directly. It uses no network.

> **Approved on December 2, 2026, with estimates included.** It is now in the Mac app. See [In the Mac app](#in-the-mac-app). The prototype's latest 3 days roughly follow the user's screenshot. Earlier history and task names are made up.

## The request

Move "Made it happen" and "Time well spent" out of the space beside the Achievements chart. Use that space for a graph of when focus happens during the day over the past 7 days, 2 weeks or month. Each focus stretch is a translucent layer. Where stretches from different days overlap, the layers fold together and look more solid.

## What the prototype does

- **Your focus day** takes the right 30% beside Past 7 days, at the same height. Time runs from top to bottom, like the Calendar. The time range fits the period's earliest start and latest finish, with at least 8 hours shown.
- **Folded** (default): every stretch from every counted day sits on one column. Each one is a layer of the same blue. The busiest minute of the period reaches 95% solid, so the full range from a single faint layer to solid is always used. The legend shows one swatch for each number of overlapping days.
- **Unfold** (or double-click, Return or Space on the graph): the layers slide apart into one lane for each day, in list colors. Days without focus keep a hatched lane. A green cap marks each day's first start. Hovering a stretch shows its date, times, length and task.
- **Reading a time:** hovering, or using ↑ and ↓ on the focused graph, shows a line and "10:20 AM · focusing on 3 of 7 days", with a dot for each day.
- **Marked on the graph and listed below it:**
  - **Usual start:** median first start of counted days, compared with the period before. Shows the earliest start when there's nothing to compare.
  - **Prime time:** the hour with the most folded focus, and on how many days there were at least 20 minutes of focus in it.
  - **Usual wrap-up:** median last finish, with the latest.
- **Counted days** follow the averages: a day counts once its focus rounds to at least 1 minute.
- **Milestones along the way** now begins with the two featured cards, keeping their colors. The newest has a "Newest" tag.

## Data for the app

- `WorkRun` in `WorkHistoryStore` has real start and end times, with pauses and breaks ending a run. It started on December 1, 2026, and keeps only 45 days. The Month view compares with the month before, which needs 60.
- Before December 1, only focus records exist. Each one has when the progress was saved and its active seconds. A stretch could be rebuilt as ending at the save time and starting that many seconds earlier. With pauses the start would be too late, and for a session with several saves it could be split wrongly.

## In the Mac app

- The user chose to include estimates. `FocusDayFold` uses `WorkRun` where it exists. A focus record becomes an estimated stretch unless timed work for the same task overlaps it, within 2 minutes. When runs are older than 45 days and removed, those days fall back to estimates, so the Month comparison still has data.
- The tab is now called **Data**, and its heading **YOUR DATA**. Internal names such as `AchievementStore` didn't change.
- `FocusDayFoldView` is the card. `AchievementOverviewLayout` gives it the chart's height when they share a row. Its graph shrinks to fit, down to 170 points.
- Estimated stretches have a dashed outline when unfolded. Folded, the legend says "Includes estimates", with an explanation on hover.
- VoiceOver and the keyboard read any time of day with the arrow keys. macOS shows no value for this element, so the time being read comes first in the label.
- The two featured cards lead Milestones along the way. There's no "Newest" tag, because they are the highest of each kind, not necessarily the newest.
- Defaults: 2 weeks, Folded. Neither choice is saved.
- `FocusDayFoldTests` checks the rules. `WorkspaceAppearanceTests.testFocusDayFoldReadsTimesUnfoldsAndFillsTheSpaceBesideTheChart` checks the card in both appearances and on the Data page.
