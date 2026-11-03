# Calendar planning prototype

Native macOS system typography, dark/light system-like surfaces, compact bordered buttons and segmented Day/Week control. Blue indicates a manually planned task, list colors remain small task-row accents, and events retain their calendar colors. Availability is a faint green background, with resize handles revealed on hover or selection. No logo or imagery is required.

Target viewport: 1440 × 940; check 1320, 1100 and 900 px widths. A 302 px task sidebar (262 px under 1000 px) leaves the timeline room to show seven days. Toolbar 62 px, day headers 59 px, all-day strip 29 px, contextual feedback footer 29 px only while a relevant message or selection is active. Keep precise editing and keyboard alternatives available; use the full visible button bounds as hit targets.

The week grid uses a 64 px hour and scrolls through all 24 hours. During pointer gestures, follow the pointer continuously; snap the committed result to 15 minutes. Manual sessions are independent of availability and task deadlines.
