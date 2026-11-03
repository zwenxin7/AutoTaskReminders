# Compact Calendar planning exploration

[Interactive preview](https://p.superdesign.dev/draft/cbc3a5a6-7299-4de0-92a1-f92b370c73fd)

[Superdesign canvas](https://superdesign.dev/teams/4d518e22-5933-4d82-b434-9b98f4bb07ec/projects/91edb63e-7636-4471-81f9-cb2cfa3a71b2)

Open `prototype.html` locally as a fallback. All prototype data is illustrative and resets on reload. Use a wide browser window for the full side-by-side view; the existing sidebar button reveals tasks in a narrow embedded preview.

Try dragging goodfire from the compact sidebar to Thursday at 2 PM: the target interval appears before release. Drag it again to create a second session; resize or move one independently, press Escape to cancel, and use Undo. Click the calendar icon on a task or press Enter on a focused task/block for precise editing. Time and duration fields support scrolling. Click a task to expand its draft fields and explicitly Save; view changes preserve its draft.

Move between weeks to see the unified range follow the calendar, or search for “Transfer” to find a task outside the current week. Custom date ranges, overdue/later sections, all-day overflow, calendar visibility, Day/Week, task-sidebar visibility and confirmed sample suggestions remain reachable. Native whole-region availability editing is preserved separately in the source change.

## Validation

`node .superdesign/calendar-flow/verify.cjs` passed actual pointer journeys for drop preview, independent sessions, cross-day movement, resize, Escape, Undo and edge autoscroll; week-following and custom ranges; global search; retained hover filtering; precise editing, wheel adjustment and bounds; availability body-click editing; Day/Week; event deletion; all-day overflow; suggestion confirmation; and no JS errors or outer-page overflow at 900–1440 px. Dark/light and narrow layouts were inspected. The remote preview was opened and its precise scheduling dialog exercised after import. Additional compact task-draft editing was exercised through the remote preview: a 60-minute draft and note survived Day/Week switching without committing, and explicit Save updated the task while leaving its editor open. The final embedded narrow preview was checked after import; the task sidebar opens on demand below 780 px.

Native availability source checks: focused Calendar suite ran 18 checks, 16 passed and 2 opt-in checks were skipped (interactive mouse journey and benchmark). These do not establish native hover appearance or pointer behavior; verify the subdued availability fill, idle/hover handles, whole-region editing, dragging and both resize edges in Xcode. No installed app was built, replaced or launched.

Only item 5 changes native source, in local commit `dc33fb4`. Items 2, 3, 4 and 6 remain prototype-only; native hover filtering (item 1) is unchanged.
