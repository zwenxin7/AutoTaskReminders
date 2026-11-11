# Settings layout and control audit

The user asked to reduce clutter and prioritize layout; they reported that Habits is basically unused and should be secondary. This revision reuses clean tracked HEAD `df9a7be` as its checkpoint. No settings defaults or saved values are migrated.

## Runtime audit

These three controls had no runtime consumers outside their editor and Codable persistence, so they are removed from all settings UI:

- `popupSize`: reminder layouts already size from their actual content; no rendering code reads this setting.
- `selectedSoundName`: `SoundManager` chooses sounds by reminder/completion event and reads only sound enabled/volume, not this selection.
- `freeDayExtraReminders`: habit scheduling reads its interval and eligibility flags, not this counter.

Keep all three model properties and Codable keys so old preferences remain readable and values are preserved. Do not reinterpret unused values or silently change reminder behavior.

## Layout

- Two visible groups: Task reminders (deadline lead time, interval, snooze) and Reminder hours (start/end).
- Task filters, Do Not Disturb and weekend/holiday rules expand in place under their corresponding group. Active task filters and configured quiet-time counts are summarized while collapsed. All-list inclusion and scheduled-reminder/DND explanations move to contextual help.
- Three secondary groups: Sound & feedback, Habits, History & app info. Habits starts collapsed, keeps add/edit/delete and its active reminder preferences, and uses a compact empty state. Sound volume appears when sounds are enabled.
- History clearing is a secondary text action inside History; its existing destructive confirmation remains mandatory. Keep the local-history opt-out available.
- One 142 pt label column; compact wheel values stay beside their labels/units. The settings content is capped at 700 pt, avoiding edge-to-edge controls in the wide Dashboard. Shared SettingsRow/SettingsGroup components supply the alignment and surface style.
- The legacy SettingsView uses the same content as Dashboard Settings, removing divergent tab/long-page organization. Existing controls continue using native inputs and established hover-wheel/precise editing; no new settings switch or mode is added.

## Verification

Native SettingsLayoutTests check common controls at 560/740 pt in light/dark appearance, initially collapsed Habit/history actions, wheel adjustment, task-filter reachability, quiet-time add/remove, sound controls and Habit/history entry points. Modified settings values are restored; the destructive history action is not invoked. WorkspaceAppearanceTests also render and exercise the actual Dashboard Settings tab. Source tests do not replace Xcode pointer, hover-wheel, appearance-accessibility and end-to-end reminder acceptance checks.

Final checks: 7/7 relevant XCTest cases passed (two native settings journeys, two default-migration cases, SettingsManager, CalendarDetector and the Dashboard tab journey). The settings/default check was corrected to assert defaults on a fresh SettingsModel rather than assuming saved preferences still equal factory values; its persistence exercise now restores its original value. The CalendarDetector wrapper also passed its 1,455 rule assertions. Native default layouts at 560/740 pt in light/dark and the actual Dashboard Settings tab were rendered and inspected. Existing hover/precise input controls are retained; pointer feel and accessibility appearance settings remain Xcode checks.
