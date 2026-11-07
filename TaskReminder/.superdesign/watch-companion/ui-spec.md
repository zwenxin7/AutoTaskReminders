# Watch companion prototype brief

User request: 那帮我把这些页面都做出prototype.这个demonstration的图，我还要让你把这些页面的关联性也做出来

Deliver a complete, clickable demonstration, an all-screen visual contact sheet and a labeled relationship map. This is authorized prototype work only, not a native implementation. Use fictional course tasks and a fixed demo clock (Saturday Nov 7, 15:00). Mac sleep, offline, synchronization, permissions and speech are simulations.

## Screens (20 distinct navigable routes)
01 home: next/current task with progress, time, Start/Continue and Today access.
02 today: compact agenda with ECON400 sessions at 15:00 and 18:00 (same task, different block IDs), PHIL163H at 16:00. Each row opens the matching detail.
03 detail: title, next step, progress, planned time and due date. Start plus on-demand Edit. Edit uses three rows (duration, next reminder, due date), not an always-visible settings grid. Can scroll.
04 notification: ECON400 review; 15:00–15:30; due tonight; progress 40%; Start, Snooze, a secondary Complete task action if room. Fits without scrolling.
05 snooze: editable delay 10 min, +/- and scroll/arrow adjustment, Confirm and Cancel. Only this planned block is snoozed. Limit to before its 15:30 end; if out of bounds show concise error and retain draft. Do not alter deadline or the independent 18:00 session.
06 snoozed: compact 15:10 reminder confirmation, View task / Done. Include Undo.
07 focus: current title/step, countdown with readable ring, Pause and End; duration extension through the duration editor, never mark task complete at timer expiry.
08 paused: frozen remaining time, Continue and End.
09 session-end: summary of elapsed focus, Update progress primary, Continue 5 min, Complete step / Complete task secondary; task and session semantics must remain clear.
10 progress: percent editor with +/- and wheel/arrow input, Save and Cancel. 100% does not automatically complete the task.
11 complete: explicit result for completed task vs step vs saved progress; Undo and return Home. Completing a step leaves the parent task open and advances the step. Completing the whole task cancels its future reminders including the second session.
12 duration: editable focus length or extension with context-specific heading, Save and Cancel. For running/paused sessions preserve pause state.
13 reminder-time: editable next reminder time, Save and Cancel; do not change deadline/planned session identity.
14 due-date: date + time editor, Save and Cancel; visible distinction from reminder time; retain draft until Save.
15 sync: offline/pending changes/error state, Show details / Retry (simulated). No persistent healthy sync text in normal watch workspace. Harness can simulate disconnected and reconnected states. Offline edits queue; reconnect clears pending queue in demo.
16 empty: quiet all-done state, Today navigation, no fake new tasks.
17 permission: first-launch explanation, Enable notifications or Later. Denial/retry is demonstrable, never claim real OS authorization.
18 watch-face (future): time/date and next-task complication; tap opens detail/current focus. Clearly labeled exploratory in presentation.
19 capture (future): simulated dictation, editable short captured title, Save to inbox / Cancel; not a microphone recording. Captured task awaits classification on Mac.
20 suggestion (future): an available period and one proposed suitable task, Start / Another / Later. Do not move confirmed plans.

## Demo shell
Three tabs: 演示 (live interactive watch + short current-page explanation + next links + recent path), 全部页面 (20 watch renders, core and future separated), 页面关系 (graph with real directional labeled connectors and clickable screen nodes). Show page count. Scenario buttons: 按时提醒, 稍后再做, 专注到结束, 离线操作, 同日两次计划, 首次使用, 后续扩展. Scenario start resets demo state explicitly. Include Reset and a timer-end shortcut in harness. Main device controls Back and Home are labeled as demo controls outside the watch.

Map groups: 入口 (home, today, permission), 提醒 (notification, snooze, snoozed), 执行 (focus, paused, session-end), 记录 (progress, complete, empty), 调整 (detail, duration, reminder-time, due-date), 连接 (sync), 后续 (watch-face, capture, suggestion). Arrows must cover every clickable route, both Save and Cancel/back destinations, completion Undo, snooze re-trigger and sync recovery; an accompanying relationship table can clarify dense cross-links. User can select a node to launch it in the demo. Connected edges highlight on selection. Show Mac plan -> sync -> watch schedule as a small clearly separated context line, not product UI.

## Interaction rules
Navigation back cancels unsaved value drafts; Save mutates only the intended field. State carries through navigation. Countdown updates from a deadline rather than resetting on render. Pause freezes it. Duration edits preserve already elapsed focus. Snooze confirmation cancels/replaces this reminder, not the deadline. A completion can be undone. All buttons must work or be clearly disabled. No fake connectivity, voice or notification claims. Provide mouse, keyboard and touch alternatives to wheel adjustment.

Hardware refinement requested by the user: use the Crown and side button according to Apple's conventions. Rotate the drawn Crown (wheel or vertical drag) to scroll overflow or adjust the focused draft. On date/time pages, tap the date/hour/minute field, then rotate. Crown press simulates system watch face, another press the App list; tapping TaskReminder resumes the same app state. Side button toggles a simulated Control Center. These system surfaces are not additional app pages. Preserve drafts and running/paused timers across them, including timer expiry during an edit. Do not repurpose system-button presses as confirm/pause/complete. Keep all simulation helpers outside product screens; browser feedback is visual, not real Taptic feedback.

## Outputs
Standalone, self-contained HTML with embedded CSS, JS and SVG. No CDNs needed. Exportable SVG relationship map and PNG demonstration/contact-sheet previews. Prototype-only readme records screen inventory, routes, verified journeys and limitations. Do not change macOS Swift sources or installed app.
