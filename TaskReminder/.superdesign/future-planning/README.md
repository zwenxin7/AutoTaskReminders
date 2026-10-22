# Future planning exploration

Interactive prototype: `prototype.html`, with `?view=day`, `?view=week`, or `?view=month` links. Frozen sample date: October 21, 2026. Everything is an in-memory demonstration; reload resets it. No native Swift source, installed app, real reminders, calendars, or preferences changed.

- **A — Choose a day:** preserve the current three-column structure, add previous/next day, a compact week strip, Today, and a native date picker. Rename Plan Today to Plan. Jump to any future date without an advance-planning setup step.
- **B — Plan across a week:** seven timeline columns share the same tasks and dates. The two task-source columns become one compact filtered list to give the calendar room. Drag between day columns; select a day heading to focus it.
- **C — Look weeks ahead:** month grid and selected-day timeline. Select a distant day, then drag to an exact time. The tradeoff is reduced space for event and task titles.

Recommendation: combine A and B as Day / Week views of one planner. The existing date picker already covers distant dates; C is an optional overview if the month context proves useful. The A/B/C tabs are comparison tools for this prototype, not proposed product navigation.

Shared behavior: full 24-hour timeline; availability is visual guidance; manual plans are unrestricted by availability; drafts survive date/view changes; Save changes confirms all edited dates together in the demo. Drag previews follow the pointer continuously and snap to 15 minutes on release. Bottom-edge resize, wheel start-time/duration adjustment, accessible precise editing, Escape cancellation, and unplanning are supported. A task has one planned occurrence in this demonstration; dragging an already planned task moves it. Scheduling does not change its deadline.

Native implementation grounding: `DailyPlanManager` already stores dated `DailyCalendarPlan` values and exposes `calendarPlan(on:)`, `calendarBlocks(on:)`, and `saveCalendarPlan(_:on:tasks:)`. `DailyPlanView` initializes the selected day and blocks from today and gates confirmation to today. An implementation should reuse these dated APIs, retain per-date drafts when navigating, refresh calendar context for the visible range, and make confirmation/callback behavior date-aware. Future plan activation still needs native source tests and Xcode verification; this prototype does not validate scheduler behavior.

Verification: `node .superdesign/future-planning/verify.cjs` passed: future date jumps, precise editing, save state, shared drafts, seven-day layout, cross-day pointer movement, resizing, cancelled gestures, actual task-source drag/drop, hover unchanged, wheel adjustment, keyboard editing, day bounds, month selection, no page overflow at 600–1480px, and no JavaScript errors. All three screenshots were visually reviewed. The local test needed a browser launch outside the shell sandbox. Superdesign CLI was unavailable due to a registry DNS error; no remote canvas or source upload was performed.

Prototype limits: changes reset on reload; one session per task; fixed sample calendar events; no live reminder delivery; narrow week columns require horizontal scrolling. No native behavior is claimed from these browser checks.
