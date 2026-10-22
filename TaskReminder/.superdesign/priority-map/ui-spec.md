# Priority map prototype interaction contract

- On first opening, no selected point or implied judgment. Clicking once or releasing a drag records a point and closes the classification panel. Hover previews without recording. Escape or Later records no classification. Keyboard arrows create a preview, Enter saves.
- Saved view offers undo, edit, next example and a small original-position map. Ordinary reminder demo offers Start/Later/Complete without asking for classification again. All effects stay in memory and are labeled as simulated.
- Semantic importance: little consequence / meaningful value / core goal or large consequence. Semantic urgency: can wait / needs near-term progress / further delay has consequences.
- Deadline simulator outside the popup: absent, 2h, 24h, 72h, 168h, overdue. No deadline means unknown, not low. Piecewise curve: 2h .95, 24h .7, 72h .4, 168h .1; interpolate. Risk floor is max(perceived urgency, deadline urgency). Overdue is a review state, not an endless highest-priority notification.
- Details are optional and collapsed. A deadline selected in details and in simulator is the same state. Saving does not require a deadline, difficulty, commitment type or duration.
- Test pointer quadrants, drag, keyboard, no default classification, undo/edit, no deadline, imminent deadline correction, preservation of importance, overdue handling, simulated reminder buttons, small viewport, dark mode and console errors.
