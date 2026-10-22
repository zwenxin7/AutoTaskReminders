# TaskReminder task details

Use the existing native macOS system typography, dark/light system surfaces, two-column list board and 310px right Deadline column. Preserve task-list color identity and original hierarchy. This prototype focuses the app chrome on the Dashboard so the task expansion can be reviewed; it does not propose replacing unrelated navigation or sync controls.

Task title 12px, metadata 10px, field labels 10–11px; 7–8px between detail rows; 9–10px internal padding; 7px task radius. Red, blue and green list accents retain subtle group tints. Avoid extra cards or borders inside task details.

Reuse the accepted compact selector language: 27–28px resting controls, 26px rows, 88px wheel height, 144px duration / 108px time / 184px date / 86px count wheels. Precise date and time inputs are native controls. Normal expanded rows adapt to the narrow Deadlines column.

No imported libraries, network fonts or remote assets are needed. Inline SVGs are UI symbols, not a replacement app logo. This prototype does not read or upload the screenshot, Swift source or real reminder data.

Dashboard home reserves a 180 × 84px map beside the date/duration/progress controls; labels are concise and classification guidance is absent. At very narrow preview widths the map becomes 116px wide and controls adapt without overflow. Deadlines retains its accepted compact layout, with no map shown by default.

Map sizing and typography are independent: the home map remains 180 × 84px, while quadrant labels stay 9px (11px line height) and axis captions stay 8px. Enlarging the diagram does not enlarge text.
