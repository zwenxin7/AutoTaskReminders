# Edge Calendar tab prototype

User request: keep Deadlines as the main/default tab and add Calendar beside it in the same screen-edge panel. Calendar shows a single day of calendar events, independently scheduled task blocks and task deadlines. Two-finger horizontal navigation is the primary day-switch interaction.

This revision is HTML/CSS/JavaScript only. It reuses clean tracked HEAD `7779dee` as the checkpoint. No Swift runtime, installed app, EventKit account or real task/event was modified. Superdesign preflight failed on registry DNS; the existing local design is extended directly without a cloud draft or source upload.

## View and data

- Deadlines stays the default. Its shared grid, equal day heights, three-row overview, 500 ms hover expansion, automatic animated collapse and reservoir progress are preserved.
- Calendar starts on today and an 08:00 time-axis position. It remembers the viewed day and time scroll when switching tabs or reopening the simulated drawer; Today returns to today's 08:00 overview.
- Show a 24-hour grid, native-style fine rules, current-time line, subdued list colors and square-edged time blocks. Events and planned task sessions occupy their actual intervals. A timed deadline is a dashed milestone label at its due time, not a fake work-duration block. All-day events and undated-within-day deadlines sit above the axis; tasks with no time never acquire an invented due time.
- Overlaps receive parallel columns; full titles/times remain in tooltips and an in-panel detail inspector. Two sessions of the same task retain independent intervals. The example also includes a cross-midnight event split at the day boundary, dense all-day items, long titles, a 23:59 deadline, and an empty day whose message stays visible at the current scroll position.
- All-day items initially show two rows, with an in-place overflow action for larger sets. These controls belong to the Calendar all-day strip; no overflow/day-collapse controls are restored in Deadlines.
- Start in an item's detail reuses the existing prototype handoff placeholder. It does not create a second timer, save a task or start a native session.
- Fictional tasks are shared between the two tabs: 26 tasks, 13 today, including two new all-day deadline examples. Calendar fixtures and scheduled sessions are also fictional. This is not evidence of real Calendar synchronization.

## Gestures and alternatives

Horizontal deltaX from trackpad or Magic Mouse input follows the pointer before committing at a width-dependent threshold. Positive horizontal scrolling reveals the next day; negative reveals the previous day. A continuous stream, including momentum, can commit only once; a 200 ms input pause releases the gesture lock. Vertical input keeps the normal time-axis scroll. Direction dominance prevents small diagonal noise from changing days; pinch/zoom input is left alone. Short gestures settle back.

Dragging empty time-axis space is a direct prototype fallback; left reveals the next day and right reveals the preceding day. Cancelled gestures restore the current page. Previous/Next/Today buttons and left/right keyboard arrows offer precise alternatives. The tab bar has normal selected/tabpanel semantics and keyboard tab switching. Adjacent rendered pages are inert/hidden from accessibility. Escape closes an open item inspector first, then the drawer. Reduced Motion disables transitions and Reduce Transparency uses the existing solid-surface fallback.

The simulated display uses overflow clipping so focus/bring-into-view cannot scroll the whole desktop inside its frame. The actual time axis remains independently scrollable. No new native app window or settings mode is introduced.

## Review and verification

Open `http://127.0.0.1:8766/prototype.html?open=1` for the default tab, or add `view=calendar` and `appearance=dark` to review Calendar directly. Serve this directory with a local HTTP server; there are no external dependencies.

- JavaScript syntax and Git whitespace checks pass.
- `node calendar-gesture-checks.cjs` executes the actual handlers against a minimal DOM/time harness: vertical vs horizontal input, following preview, continuous momentum, reverse/short/pinch/shift wheel input, keyboard, left/right drag, cancellation and 23:59/end-of-day rendering pass. This harness does not prove hardware feel or rendered layout.
- In the in-app browser, a real horizontal scroll action changed Nov 11 to Nov 12 even with a large scroll amount; reverse scrolling returned to Nov 11. A vertical action moved the axis from 448 to 736 px without changing the date, and switching dates retained that time position. These observations are separate from the simulated input checks.
- Browser review confirmed default Deadlines selection, equal collapsed cells, three-row behavior, keyboard expansion to all 13 tasks, tab switching, item details/Escape, Previous/Next/Today, dense all-day expansion and the empty date. Empty-day feedback remained 55 px inside the time viewport after retaining a 704 px scroll position. Light/dark renders and the narrow 248 px panel are inspected without horizontal header overflow.

Physical trackpad/Magic Mouse momentum feel and browser-specific system back/forward gesture ownership still need the user's device review. Future native integration must read the existing Calendar/Reminders and independent planning snapshots, preserve source identities, and reuse the existing popup/session owner; this prototype does not establish that integration, macOS Spaces behavior or focus ownership.
