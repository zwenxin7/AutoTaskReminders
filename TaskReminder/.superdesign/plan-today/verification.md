# Plan Today calendar prototype

Interactive artifact: `prototype.html`. Previous list version retained in `list-prototype.html`. Sample task/calendar fixtures use October 14, 2026 with a demo clock initially at 09:30. No Swift source, installed app, Calendar, Reminders, or preferences were modified in this round.

Run `node .superdesign/plan-today/verify.cjs` with the bundled Playwright runtime and an isolated Chrome profile. Checks:

- Three columns, imported calendar task, typed availability, occupied events and protected anchor.
- Actual source-card drag/drop, existing block move and bottom-handle resize; 15-minute snapping; schedule/edit/remove dialog.
- Whole-window availability coverage, overlaps, protected anchor conflicts, 15-minute boundaries, four task slots plus one anchor, source return and range filtering.
- Confirmation, no draft reminders, no early popup, exact start/late wakeup, once-per-delivery state, DND/other-popup/focus blockers, explicit snooze and end exclusion.
- Focus start/finish and completion, expired-window replanning, missed blocked windows, backward-clock behavior and invalidation after plan edits.
- Responsive 1100/800/390px widths and no JavaScript errors.

Final automated verification passed, including actual movement of an existing block.

Desktop calendar, planned calendar and reminder simulation screenshots visually inspected. The tiny block edit/resize handle overlap found by the first test was repaired. Screenshot files: `calendar-overview.png`, `calendar-planned.png`, `reminder-preview.png`, `calendar-mobile.png`.

Reminder behavior is an HTML simulation, not validation of native popup integration. The native source currently stores daily task IDs without scheduled start/end; `ui-spec.md` records the proposed shared calendar-plan data and scheduler requirements.

Local preview: `http://127.0.0.1:8847/prototype.html` while the existing localhost server runs; the HTML also works directly in a browser. The existing in-app preview tab was refreshed to the calendar prototype.

No Superdesign export was attempted this round. The reference screenshot and Swift source remain local following the prior approval rejection.
