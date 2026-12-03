# Pill drag area

Interactive prototype, December 2, 2026. Open `prototype.html` directly, or serve this folder (the `superdesign` entry in `.claude/launch.json`). It uses no network.

> **Prototype only. Not approved, not in the app.**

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

## For the app, if approved

- Store `{x, y}` points in UserDefaults. `MiniProgressLayout.clearArea(on:)` shrinks by that amount from the right and bottom, clamped per screen. Everything already placed from it follows: pill, hover summary, session picker, timer, add window and the collapse animation.
- Drag: the panel's `performDrag(with:)` would let macOS move it freely, so track the drag by hand instead and clamp each step. Start it only after 4 points of movement, so SwiftUI buttons still get clicks.
- Add **Reset Pill Position** to the `MenuBarExtra` menu.

## Open questions

- Should ⌥ + arrows stay, or should VoiceOver users only get the reset item?
- Should the area show while dragging (default here), or never?
