# Seven-day edge calendar prototype

Open `prototype.html` in a browser, or serve this directory locally. No dependencies. This is a separate study from `../desktop-deadlines/`; the original full-feature drawer is retained.

The collapsed left-center handle opens after 160 ms of pointer hover; leaving closes after 380 ms. Click / keyboard activation also opens. Escape or the collapse button hides it. Keyboard focus inside prevents automatic closure. One panel moves between the simulated displays.

The panel shows today plus six days, based on America/New_York at page load, including empty dates. Width is one sixth of its display, bounded to 248–360 CSS px for readable controls. It has an 11 px outer radius, straight internal grid lines, and no nested task cards. Day sections grow with their contents; overflow is scrollable on short displays or while the active timer occupies space. Start, pause/resume, completion and Undo use fictional in-memory data. State survives scene changes and drawer closure, and resets on reload / Reset. This study focuses on browsing and starting tasks; the original prototype remains the reference for task editing, drafts, overdue disclosure and custom ranges.

Preview controls outside the product panel simulate Desktop, Full-screen, Split View, Two displays and light/dark appearance. They do not establish native always-on-top behavior, focus ownership, Spaces, real multi-monitor support, sleep/wake recovery or real reminder synchronization. Native implementation remains a separate source-first task.

Superdesign CLI preflight failed with npm registry DNS resolution errors. No cloud draft or upload was completed. This prototype was authored locally. Tracked project sources were clean at HEAD `15b5d05` before edits, which serves as the checkpoint; pre-existing ZIP and Xcode user-state artifacts outside this source folder were left untouched.

Verified in the in-app browser: edge entry opens after the hover delay; seven day cells including the empty day; the default seven-day content fits the compact panel (544 px content / 544 px viewport) without horizontal overflow; long title wrapping; direct Start and Pause; completion count changing from eight to seven and Undo restoring eight plus the paused session; scene changes preserving session state; moving the single drawer to the second display; light Desktop and dark Split View rendering. JavaScript syntax and Git whitespace checks passed.
