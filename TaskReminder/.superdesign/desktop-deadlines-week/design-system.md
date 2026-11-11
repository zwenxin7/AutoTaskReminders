# Native macOS edge calendar

Selected direction: light native translucency, fine grid lines and restrained color.

- Keep the existing seven-day geometry, equal collapsed heights, 28 px task rows, shared rectangular cells, progress-fill width and all interaction timings.
- Use system typography: 16 px semibold heading, 11 px regular task titles, 21 px light date numerals, 8.5–10 px secondary text. Preserve full-title hover and accessibility text.
- Outer radius 12 px. Use a thin translucent system material, a quiet shadow and 0.5 px shared separators. Internal cells remain square and contiguous.
- Native list colors still supply progress fills: 16% opacity in light appearance, 24% in dark. Fill the actual fraction of the entire row; never replace it with a small progress bar.
- Today uses the system blue with a very light day tint. Row hover gently emphasizes the existing Start icon without adding a control.
- Support light/dark appearance, system Reduce Transparency and Reduce Motion. Keep secondary information readable rather than fading the whole row.
- Prototype and native SwiftUI styling should remain aligned. Browser blur is only a visual approximation of AppKit/SwiftUI material.
