# Focus day fold

Interactive prototype, December 2, 2026. Open `prototype.html` directly. It uses no network.

> **Not approved yet.** The latest 3 days roughly follow the user's Achievements screenshot. Earlier history and task names are made up.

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

## Open questions

1. Use only `WorkRun` (accurate, but about one day of history now), or fill earlier days from focus records and mark them as estimated?
2. Keep `WorkRun` for at least 60 days so the Month comparison works?
3. Default range: 2 weeks (here, because 7 days currently has only 3 counted days) or 7 days to match Past 7 days?
4. Is the Milestones row the right new home for the two cards?
