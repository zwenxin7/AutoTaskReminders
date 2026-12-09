# Small To-Dos basket in the pill

Interactive prototype, created December 9, 2026. Open `prototype.html` directly. It uses sample data and no network. Not built in the Mac app yet.

## Goal

The user asked for small to-dos to live in a basket on the pill, unfolding from there when clicked.

## The pill

- A basket icon is added to the left of Dashboard. The pill grows by one 51 px icon. Dashboard and + stay where they are.
- A blue count on the basket shows how many small to-dos are left. It is hidden when the basket is empty.
- Hovering and VoiceOver say "Small To-Dos, 4 left", or "empty".

## The basket

| To do this | Do this |
|---|---|
| Open | Click the basket. The list unfolds up out of the icon, ready to type. |
| Add | Type and press Return. The field stays ready for the next one. |
| Finish | Click the circle. The to-do slides into Done today, which is folded under the list. |
| Rename | Double-click a to-do. Return saves, Escape cancels. |
| Delete | Hover over a to-do and click the trash icon. |
| Close | Press Escape, click the basket again, or click anywhere outside. It folds back into the icon. |

- The reminder setting (Remind me every 30 min) sits at the bottom, as in today's Small To-Dos window.
- **Reminder (decided December 9, 2026: shake only):** when the Small To-Dos reminder is due, the basket gives a small shake. No window opens until the user clicks it.
- Only one panel opens above the pill at a time. Opening the basket closes the + window and keeps its draft.

## Questions before building

1. Should the basket replace the separate Small To-Dos window everywhere, or only from the pill?
2. Is growing the pill by one icon fine, or should the basket share space with Dashboard and +?

## Before building it in the Mac app

- Change `DesktopCompanionPill` (`Popup/MiniProgressPetView.swift`). Reuse `QuickTodoStore` and the rows from `QuickTodoListView`.
- Like the + window, only clicking the basket may take focus. Count the basket as an open panel in the outside-click code.
