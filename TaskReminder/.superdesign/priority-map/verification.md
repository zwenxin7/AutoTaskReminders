# Verification — 2026-10-14

Local prototype and the live Superdesign preview passed the Playwright interaction check in verify.cjs. Verified no preselected point, hover without save, one-click dismissal, drag release, keyboard commit, undo, edit, skipped judgment, sample switching, unknown deadline, imminent deadline correction without changing perceived importance/urgency coordinates, overdue review, simulated Start/Later/Complete actions, dark-mode text contrast and background, and no horizontal overflow at 390px. No JavaScript page errors.

Screenshots overview.png, hover.png, dark.png and mobile.png were captured from the published preview. Local light, dark and narrow-screen layouts were visually inspected. Published HTML matches the local prototype, draft a387fe59-5719-475b-aac7-333059f54a6d version 3.

Simulation only: does not modify Swift source, real reminders, calendars, preferences, installed bundles, or application state. Deadline curve is illustrative; real scheduling would additionally need remaining effort and feasible work windows.
