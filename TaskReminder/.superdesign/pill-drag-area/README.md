# Pill drag area

Interactive prototype, December 2, 2026. Open `prototype.html` directly, or serve this folder (the `superdesign` entry in `.claude/launch.json`). It uses no network.

> **Approved on December 3, 2026, with the width narrowed to a tenth. It is now in the Mac app.** See [In the Mac app](#in-the-mac-app).

## The request

The pill went behind the Dock. That was fixed separately (`DockClearance.swift`: the pill now keeps clear of the Dock's full size, shown or hidden, plus magnification). The user then asked about dragging the pill. Free placement and snapping to a corner were discussed. The user chose a set area in the bottom-right corner, a tenth of the screen's width to the left and a quarter of its height upward (the width was narrowed from a quarter after the first look).

## What the prototype does

- **Drag from anywhere on the pill**, buttons included. A press that moves less than 4 points is a click, so the Dashboard, + and ring buttons work as before.
- **Area:** from its usual spot, the pill can move up to a tenth of the screen's width to the left, and a quarter of the height above the Dock upward. At the edge it stops, and that side of the area turns solid. The area and the Dock line show while dragging, or always with **Show area → Always**.
- **Room for the tallest panel:** the expanded timer (304 pt) must still fit below the menu bar, so short screens can go less high than a quarter.
- **Never into the Dock:** the area's bottom is the Dock clearance, so the pill can't be dragged behind the Dock, shown or hidden.
- **Panels follow:** + and the ring open above the pill's new spot, right-aligned with it. Dragging closes an open panel.
- **One saved move for all displays.** On a smaller display it's cut down to fit, and the original is kept for when a larger one returns. The readout says when that happens.
- **Reset:** bell menu → **Reset Pill Position**, disabled at the usual spot. The pill slides back.
- **Keyboard:** with a pill button focused, ⌥ + arrow keys move it 10 points.

Numbers on your Mac (16″, 1710 × 1107, 59 pt Dock icons, magnified to 76): up to 171 pt left and 254 pt up.

## In the Mac app

- `MiniProgressLayout` has the rules: `pillMoveLimit`, `clampedPillMove` and `movedArea`. `MiniProgressController.companionArea()` is the Dock-clear area moved with the pill. The pill, hover summary, session picker, timer, add window and collapse animation are all placed from it.
- `InteractivePanel` turns a press in the pill's row into a drag after 4 points. To the control under the pointer it looks like dragging off and releasing outside it, so no button fires. Presses in session details above the row never drag.
- `PillDragAreaOverlay` outlines the area while dragging, in a window that ignores the mouse. A side turns solid when the pill reaches it. There's no Dock line, because the area's bottom is already the Dock clearance.
- The move is saved in UserDefaults (`desktopCompanionPillMove`), once for every display, and fitted to each display. A drag stays on the display where it started.
- **Reset Pill Position** shows in the menu bar menu only once the pill has moved.
- **No ⌥ + arrows.** The pill must never take keyboard focus from other apps. VoiceOver has Move pill left, right, up and down (20 points each) and Reset pill position instead.
- `MiniProgressTests` checks the limits on 16″, 13″ and short screens, clamping, the moved area, the click threshold, and saving.
