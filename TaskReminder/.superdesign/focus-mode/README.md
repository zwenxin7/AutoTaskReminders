# Focus mode

Interactive prototype, December 3, 2026. Open `prototype.html` directly, or serve this folder (the `superdesign` entry in `.claude/launch.json`). It uses no network. Not built in the app yet.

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
- **Only Pause and Leave.** Progress, notes, mode and durations stay in session details. Coming back to the Mac to finish is one Esc away.
- **Dark by default**, readable across a room and calm in a dim space. The demo has Light too.

## Demo controls

- **60×** speeds up time. **Skip to 10 s before the end** shows a phase ending.
- **A planned reminder arrives** shows the reminder over focus mode.
- **Try it full screen on this Mac** shows the mock screen at full size, to check the digits from across the room. Esc leaves both.

## Questions for the user

1. Keep both entries (⤢ beside Start and ⤢ in the strip), or only the strip?
2. Should a task start straight into focus mode when a setting is on, or always by choice? The prototype has no setting.
3. Dark always, or follow the Mac's appearance?
4. With several displays, cover only the pill's display (prototype), or all of them?
5. Should the iPhone's focus screen get the same look later?
