# Prototype verification

- Local file: prototype.html; screenshots: overview.png, overview-light.png, priority-on-demand.png and narrow.png.
- `node .superdesign/task-details/verify.cjs` passed. Uses local Playwright with fictional page data.
- Measured revised task heights: 180px in home and the unchanged 135px in Deadlines. Home shows a 180 × 84px directly editable four-quadrant map; Deadlines has no default map. No classification question or empty notes state appears. The Deadlines task-card screenshot is pixel-identical to deadline-baseline.png.
- Checked hover stability, wheel keyboard changes, precise date/duration, simultaneous updates in both placements, due-date regrouping, progress and notes, optional priority/settings/goal editing, timed dates, retained failed edits and retry, completion/undo and overdue expansion.
- Checked card and page overflow at 320, 390, 740, 960, 1100 and 1440px. Inspected dark and light screenshots and the on-demand priority state.
- Superdesign CLI preflight could not reach the configured npm registry (ENOTFOUND). No remote canvas draft was created or updated, and no Swift source was exported. This is the local prototype fallback.
- Only the design artifact and the lasting AGENTS.md rule were changed for this request. App source and the installed app remain unchanged. No packaging, installation or app-data operations were performed.

The Dashboard map revision also checks pointer preview without mutation, cancellation restoring the saved point, keyboard edits, shared updates and scoped on-demand maps in Deadlines. This remains a prototype-only revision.

## Source implementation · 2026-10-19

Implemented the accepted prototype in the shared `DashboardTaskRow`, with explicit dashboard/deadlines presentation. Dashboard uses a 180 × 84 compact plot with 9pt quadrant and 8pt axis text; Deadlines opens priority editing on demand. Classification retains the full presentation. Routine edits autosave after settling; progress dragging saves on release. Closing flushes pending edits, failures retain the draft with Retry, and persistence merges against the latest canonical task to preserve synced fields. Empty notes and repeated classification copy are omitted. Notes, secondary task settings and goal editing stay in the task area. Native completion uses the existing scheduler completion behavior.

Changed source: `Dashboard/DashboardView.swift`, `Dashboard/DeadlineColumnView.swift`, `Components/PriorityMapView.swift`, `Components/HoverWheelPicker.swift`. Added source tests: `../Tests/CompactTaskDetailsTests.swift`.

Final source verification: 70 tests passed, 0 failures, covering compact native layout, two-editor merging and failure retry, existing dashboard edits, deadline grouping, date/picker rules, priority assessment, classification, focus timers and calendar planning. `git diff --check` passed. Native screenshots: `native-dashboard.png`, `native-deadlines.png`, `native-deadlines-narrow.png`; ordinary expanded cards fit within 180px/140px respectively, with timed tasks and notes allowed to grow. Hover panels align inward, with the existing precise edit and scroll interactions preserved.

Next: user tests Dashboard home and Deadlines from Xcode, including wheel hover/scroll/precise editing, map drag/keyboard/cancellation, notes, and saving from both placements. No packaging, installation, or installed-app launch performed.
