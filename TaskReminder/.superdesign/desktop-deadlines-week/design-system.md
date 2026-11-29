# Native macOS edge calendar

Selected direction: light native translucency, fine grid lines and restrained color.

- Native layout: center Today in seven visible days. Today grows to fit its tasks, and the other six visible days shrink equally to at least three rows (85 px). Use secondary text for past dates and finished task titles, and replace Start with a checkmark in the list color. Show the number of days late in red and any planned time in secondary text. The prototype keeps the earlier equal-height layout.
- Keep the 28 px task rows, shared rectangular cells, progress-fill width and the 500 ms hover / 120 ms leave delays. Animate expansion over 340 ms and collapse over 260 ms, retargeting interrupted transitions from the current height.
- Use system typography: 16 px semibold heading, 11.5 px regular task titles, 21 px light date numerals, 8.5–10 px secondary text. Preserve full-title hover and accessibility text.
- Outer radius 12 px. Use a thin translucent system material, a faint inner-edge highlight, a compact quiet shadow and 0.5 px shared separators. Internal cells remain square and contiguous.
- Native list colors still supply progress fills: 16% opacity in light appearance, 24% in dark. Fill the actual fraction of the entire row; never replace it with a small progress bar.
- Today uses system blue only in the date gutter; keep task surfaces neutral. Use a fixed 44 px right-aligned time column beside the existing Start icon. Empty dates retain equal blank space without visible empty-state labels; preserve their meaning for screen readers. Row hover gently emphasizes the existing Start icon without adding a control.
- Support light/dark appearance, system Reduce Transparency and Reduce Motion. Keep secondary information readable rather than fading the whole row.
- Prototype and native SwiftUI styling should remain aligned. Browser blur is only a visual approximation of AppKit/SwiftUI material.

- Edge entry: a static 20 × 68 px calendar tab inside a 22 × 88 px hit region, with a blue calendar glyph and short blue grip. Use a contrasting material surface and fine outline on light/dark backgrounds. Hover brightens over 140 ms; keep the existing 160 ms reveal delay. No idle pulsing, recurring timers, new settings or persistent labels. Respect Reduce Motion and Reduce Transparency.

- Keep Deadlines and Calendar as adjacent text tabs in the existing header. Calendar uses a single-day timeline, a small date-navigation row, pinned all-day items and parallel columns for overlaps. Preserve soft source colors and fine time-grid rules. Mark timed deadlines as milestones; their height must not imply planned duration. Horizontal input changes the viewed day; vertical input scrolls time without changing the day. The Calendar tab is currently prototype-only.
