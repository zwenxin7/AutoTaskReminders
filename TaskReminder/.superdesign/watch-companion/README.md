# TaskReminder · Apple Watch companion prototype

2026-11-07 · Prototype only. macOS Swift sources and the installed app are unchanged.

Open `prototype.html` directly in a browser; it is self-contained and needs no network, build, account, microphone or Apple permissions. The local preview is `http://127.0.0.1:8767/prototype.html` while its local server is running.

## Three connected views

- **交互演示**: a clickable Watch SE concept at 162 × 197 logical points, enlarged 1.6×. Seven starting scenarios, explicit demo controls outside the watch, and a recent navigation trace.
- **全部页面**: all 20 actual screen renders. Click a watch to inspect that page interactively. Core and future scope are separated.
- **页面关系**: 20 selectable nodes, labeled principal paths, incoming/outgoing inspectors and a complete 65-entry transition table including Save, Cancel, contextual Back and Undo. Hardware/system transitions are explained separately. Download the principal-path SVG from this view.

## Native hardware interaction

- **Rotate the Crown**: scroll overflowing lists/details. On snooze/duration pages, each detent adjusts one minute; on progress, five percentage points. Tap a date/hour/minute field to choose it, then rotate to adjust only that draft field. A green outline identifies the active value. Save remains explicit; touchscreen +/- and direct entry remain available.
- **Press the Crown**: simulate the system watch face; press again for the App list, then tap TaskReminder to resume the same page and draft. The app never assigns confirmation, pause or completion to a Crown press.
- **Press the side button**: simulate opening/closing system Control Center, preserving running/paused timers and drafts. No actual system settings change.
- In this desktop prototype, use the wheel or drag up/down on the drawn Crown. Keyboard arrows and the clearly labeled external Crown buttons provide alternatives. Browser feedback is visual; native Crown haptics are not simulated.
- System surfaces are separate from the 20 app screens and the future complication concept. Timer expiry while an editor is backgrounded does not erase its draft; the ended session remains reachable for review.

These conventions follow Apple's [Digital Crown guidance](https://developer.apple.com/design/human-interface-guidelines/digital-crown) and [button/gesture reference](https://support.apple.com/en-ie/105063), using the watchOS 10-or-later system-button convention. The user's SE generation is unconfirmed; no Ultra Action button or model-specific gesture is assumed.

## Screen inventory

| # | Screen | Scope |
|---|---|---|
| 01 | 下一件事 | Core |
| 02 | 今日安排 | Core |
| 03 | 任务详情 | Core |
| 04 | 到点提醒 | Core |
| 05 | 稍后提醒 | Core |
| 06 | 已延后 | Core |
| 07 | 正在专注 | Core |
| 08 | 专注暂停 | Core |
| 09 | 结束本次 | Core |
| 10 | 更新进度 | Core |
| 11 | 结果与撤销 | Core |
| 12 | 专注时长 | Core |
| 13 | 下次提醒 | Core |
| 14 | 截止日期 | Core |
| 15 | 连接与待同步 | Core |
| 16 | 今天已完成 | Core |
| 17 | 首次授权 | Core |
| 18 | 表盘入口 | Future exploration |
| 19 | 语音新增 | Future exploration |
| 20 | 空闲时推荐 | Future exploration |

The seven scenarios are: timely reminders, snooze, focus, offline operations, two same-day sessions, first use, and future features.

## Verified behavior

35 local browser checks passed: 21 end-to-end/layout checks, 4 targeted recovery/export checks and 10 fresh hardware interaction checks. Coverage includes real button navigation, all screen renders and graph nodes, date/time draft cancellation and saving, wheel adjustment, explicit progress save at 100% without task completion, independent same-day blocks, timestamp-based timers, pause-preserving duration edits, current-task identity, timer expiry, step/task completion and Undo, queued offline edits and retry after a simulated sync failure, permission branches, editable simulated capture, suggestion isolation, long titles, gallery typography, and a 390px presentation viewport. The hardware checks exercise actual pointer wheel/drag, keyboard, Crown/side-button clicks, independently focused date/time fields, real content scrolling, draft preservation across system surfaces, running/paused timers and background expiry recovery.

The main suite observed zero page errors and zero external network requests. Browser automation used a temporary local Playwright harness; no Swift build or native Watch testing was performed.

## Deliberate limits and tradeoffs

- Notifications, permission prompts, Mac sleep, synchronization, voice input and cloud recovery are simulations. They do not establish actual watchOS delivery or background reliability.
- A real Watch target, native notification scheduling, shared cloud model and conflict resolution remain to be implemented. This prototype does not choose the final iPhone-bridge versus independent-CloudKit architecture.
- State is in memory and resets on reload. It never reads or modifies real tasks.
- Task details and secondary completion choices on the end-session page may scroll. Primary reminder, timer, numeric/date/time editors, result and recovery screens fit the conservative small viewport. Long task names are limited to two lines on glance screens; full detail belongs on demand.
- The SVG shows principal paths. Dense conditional, cancellation and Undo paths are available by selecting a node and in the complete table; they are not all drawn on top of one another at once.

## Files and delivery

- `prototype.html`: authoritative clickable demonstration; inline CSS, SVG icons and JavaScript, no dependencies.
- `page-map.svg`: derived shareable principal-path diagram.
- `design-system.md`, `ui-spec.md`, `tokens.css`: concept constraints and design intent. The delivered implementation takes precedence where the concise final layouts refine the initial brief.
- Demonstration, all-page and diagram PNGs are stored outside the Git repository in this chat's visualization output folder.

Superdesign project creation succeeded, but its generation/upload step was rejected by automatic approval review because it would send local context to a third-party service. No draft was generated or imported, and no source/context was uploaded by that rejected action. The final prototype was authored, tested and rendered locally; the unused remote canvas is not the delivery artifact.

The tracked project was clean at the start, so existing HEAD was reused. The pre-existing `../TaskReminder.zip` archive remains untouched and untracked; it is not included in this change.
