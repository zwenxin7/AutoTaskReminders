# Focus mode

Interactive prototype, December 3, 2026. Open `prototype.html` directly, or serve this folder (the `superdesign` entry in `.claude/launch.json`). It uses no network.

> **Approved on December 3, 2026 with the defaults below, and built in the Mac app.** See [In the Mac app](#in-the-mac-app).

## The request

The user asked for a focus mode while doing a task: the timer full screen, for work that doesn't need the laptop (paper, reading, a call). Prototype first, including the steps from starting the task to entering focus mode.

## The flow

1. **Reminder.** A planned reminder pops up as today, with Start and Later. New: a quiet **⤢** beside Start, "Start in focus mode".
2. **Timer starts.** Start opens session details above the pill as today. New: **⤢** in the timer strip, between pause and collapse. It's in the strip, not only in details, so it's there whenever the strip is.
3. **Focus mode.** One window covers the display the pill is on, menu bar and Dock included, without a new Space. Shown: task title and next step, the clock, a large countdown (about 340 pt on a 16″ screen), when it ends, a thin progress bar in the list color, time worked and the cycle. Controls (Pause, Leave) and the pointer fade after 3 seconds without movement. Space pauses, Esc leaves.
4. **Back at the Mac.** Esc or Leave returns the pill exactly as it was (details, strip or ring), with the same running timer and any progress or note draft.

## Rules in the prototype

- **One clock.** Focus mode is another view of the existing session timer, not a new timer. Pause in focus mode pauses the pill, and the reverse.
- **States** use the timer's existing colors: list color while focusing, orange while paused (digits dimmed), green on a break, red when a phase ends.
- **Phase ends** need no mouse to read: the screen edge pulses three times, the usual sound plays, and the choices (Start 5-min break, Keep working, Leave; or Start next focus, 5 more minutes, Leave) stay visible without fading.
- **Planned reminders** still show on top, with Start and Later, following the rule that planned reminders take priority even while another timer runs.
- **Display stays awake** while focus mode is open and the timer is running. A paused timer lets the display sleep after the usual time.
- **Simple timer** shows elapsed time counting up, with "Planned until 2:45 PM".
- **Only Pause, Theme and Leave.** Progress, notes, mode and durations stay in session details. Coming back to the Mac to finish is one Esc away.

## Theme (added December 3, 2026)

The user asked for a choice between light and dark, and a few looks to pick from a Change theme button.

- **Theme** sits between Pause and Leave, and fades with them. **T** opens it too.
- It opens a panel at the bottom of focus mode. The time stays visible above it, so each choice shows on the real screen.
- **Appearance:** Light, Dark or Match Mac (follows the Mac's light or dark setting, live). Dark is the default.
- **Style**, seven tiles that preview the current appearance. Revised the same day: the user kept Flip, asked for it to really flip, and asked for more inventive forms than Minimal, Ring, Paper and Aurora, which were dropped.
  - **Flip** (default): a split-flap card per digit. When a digit changes, the top leaf falls and the next digit's bottom leaf lands (0.5 s), darkening as it turns.
  - **Hourglass:** sand runs from the top bulb into a growing pile. It turns over when a break or the next focus starts. The stream stops while paused.
  - **Tide:** water fills the screen behind the time and goes out as the time runs down, with slow waves. Green water on a break.
  - **Sunset:** the sky goes from day to sunset (or sunset to night with stars, in Dark) and the sun sinks into the sea at the end. The sun moves down the right side, away from the numbers.
  - **Candle:** a candle burns down beside the time and goes out with a wisp of smoke when time is up. The flame shrinks while paused.
  - **Minutes:** one dot per minute of the phase. Spent minutes turn into empty rings and the current one drains like a small pie.
  - **Words:** the time left as a sentence ("Twenty-five minutes left"), with the exact time small underneath.
- Each click applies at once, with no Save. Done, Esc or T closes the panel. The first Esc only closes the panel; the next leaves focus mode.
- One choice is saved for every task (the prototype keeps it in the browser).
- Every style keeps the same state colors for the phase label: orange while paused, green on a break, red when time's up. Flip and Words keep the progress bar along the bottom; the others show progress in their own shape. Movement stops when Reduce Motion is on.
- The demo bar's Mac appearance buttons stand in for the Mac's setting, for Match Mac.

## Demo controls

- **60×** speeds up time. **Skip to 10 s before the end** shows a phase ending.
- **A planned reminder arrives** shows the reminder over focus mode.
- **Try it full screen on this Mac** shows the mock screen at full size, to check the digits from across the room. Esc leaves both.

## Decisions

- December 3, 2026: keep all seven styles (Flip, Hourglass, Tide, Sunset, Candle, Minutes, Words).

## Questions for the user

1. Keep both entries (⤢ beside Start and ⤢ in the strip), or only the strip?
2. Should a task start straight into focus mode when a setting is on, or always by choice? The prototype has no setting.
3. With several displays, cover only the pill's display (prototype), or all of them?
4. Should the iPhone's focus screen get the same look later?
5. Should a phase change have its own moment in each style (the hourglass turning over is the only one so far)?

## In the Mac app

Built December 3, 2026, with the defaults offered for the open questions: both ⤢ entries, no setting to start in focus mode, only the pill's display, iPhone unchanged, and only the hourglass marks a phase change.

- `Models/FocusMode.swift`: theme (appearance × style, saved in UserDefaults as `focusModeTheme`), `FocusModeReading` (what to show for a session, from the same item and clock as the pill), minute dots and the Words sentence.
- `Popup/FocusModeController.swift`: one borderless window over the pill's display, above the menu bar and Dock. Holds a display-sleep assertion only while the timer runs. Esc, Space and T come from a local key monitor. `WindowPresenter` raises popups at reminder level above it.
- `Popup/FocusModeView.swift` and `FocusModeStyles.swift`: the screen, the controls and the theme picker; each style draws in its own coordinate space and scales with the display.
- Entries: `MiniProgressView` strip (⤢), and `StartInFocusModeButton` beside Start in `TaskAlertView` and Start step in `StepTaskAlertView`. `MiniProgressController.enterFocusMode` opens it; `closeWindow` closes it with the session; clicks in it never fold the pill.
- `Tests/FocusModeTests.swift` covers the theme, readings, words, keys, keep-awake, idle fading, the strip entry and session end, and renders every style in both appearances (set `FOCUS_MODE_SNAPSHOT_DIR` to keep the images).
- Differences from the prototype: the in-page reminder banner is the real reminder popup, raised above focus mode; the Simple timer says "Time worked" when the session has no planned length.
