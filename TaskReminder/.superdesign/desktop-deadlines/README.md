# Desktop Deadlines interactive prototype

Open `prototype.html` directly in a browser, or serve this folder on localhost. No dependencies or app connection are required. Data is fictional and resets when the page reloads; Reset restores the demo without reloading.

- Hover a left-edge tab to open; leave to collapse when not editing.
- Click a task to edit. Hovering values does not edit them; scroll or use arrow keys to adjust, or click for precise entry.
- Save explicitly commits draft values to the simulated Dashboard. Saving keeps task details open. Closing task details also explicitly saves.
- Collapsing the drawer preserves unsaved edits. Editing prevents automatic collapse and hover-based screen migration.
- Two screens: each has a tab; click the other tab to move the same live drawer, retaining drafts and scroll.
- Desktop / Full-screen app / Two screens and appearance controls are outside the simulated product UI.

Verified in the in-app browser through fresh UI interactions: hover open/leave close in the full-screen scene; duration wheel and keyboard adjustments; draft isolation from Dashboard; collapse/reopen and cross-screen draft retention; explicit Save and both Dashboard snapshots updating; precise due-date edit; note draft/save; on-demand priority editing; Start/Pause; completion updating both tab counts; overdue and Show all including long titles; 30-day range crossing into December; compact detail layout without horizontal overflow; light/dark rendering. Browser simulation does not establish real macOS Spaces, focus, multi-monitor, sleep/wake or EventKit behavior.

Delivery is local. The Superdesign generation request was rejected by automatic approval review because it included local project context for an external service. No context upload or remote draft was completed. The local prototype was authored and verified instead; no Swift functionality, real reminders, installed app, login items or packaging were changed.

`expanded.jpg` and `two-screens.jpg` show actual rendered prototype states. `design-system.md`, `tokens.css` and `ui-spec.md` preserve the design brief for iteration.
