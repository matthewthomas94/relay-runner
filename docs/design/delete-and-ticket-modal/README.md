# Two-step Delete and a leaner ticket modal (RR-593)

## Two-step Delete

Every Delete for tickets and notes is one shared control, `ConfirmDeleteButton` (`Sources/relay-runner/Board/ConfirmDeleteButton.swift`), built on the kit's danger button (`SharedActionButtonChrome`, `.settingsDanger`). It is used by the ticket modal, the ticket edit modal, and the note pane. The note pane's "Delete this note?" alert is gone.

- **First press:** the label swaps from "Delete" to "Confirm?" with `RelaySwap` (`.text` style). Nothing is deleted. Both labels reserve their width, so the buttons beside it don't move.
- **Second press within 4 seconds:** deletes.
- **Reset:** back to "Delete" after 4 seconds, or when the pointer leaves the button, keyboard focus leaves it, the window stops being active, the button is disabled, or the surface closes.
- **After deleting:** the modal or pane closes, and the card leaves its column or the notes list with the board's leaving transition while its neighbours close the gap (`RelayMotion.change`). A deleted note now leaves the list straight away instead of waiting for the library to reload. Under Reduce Motion the swap and the exit are opacity crossfades.

No new tokens or components beyond the control itself.

The other destructive buttons (Remove project, Unpair, Clear All Takes, Forget this Mac on the phone) aren't Delete buttons and keep their existing confirmations. Relay Remote has no Delete.

## Leaner ticket modal

- **Header:** the ticket id and title. The project name and folder path are gone; Reveal in Finder covers the location.
- **Fields:** Status, Priority, Ticket state, Branch, Provider, Worker effort, Activity (`ProgramTicketDetail.metadataLabels`).
- **Removed from view:** execution mode, run state, run ID, attempt, worker model, sizing rationale, provider notes, last error, plus depends on, waiting on and canceled. All of them remain in the ticket file and in every agent-facing view.
- **Content:** Description and Acceptance criteria, plus a spike report or attached images when the ticket has them.
- Board cards and the edit modal are unchanged apart from the Delete control. The Relay Remote ticket view showed none of the removed fields, so it is unchanged.

## Stills and clip

| File | Shows |
|------|-------|
| `before-ticket-modal.png` / `after-ticket-modal.png` | The RR-588 ticket modal before and after. Before: repository name, folder path and fourteen fields push Description below the fold. After: id, title, seven fields, Description and Acceptance criteria. |
| `before-delete.png` | The old one-press Delete. |
| `after-delete-rest.png` / `after-delete-armed.png` | The shared control at rest and after one press. |
| `after-board-modal-armed.png` | The modal on the board after one press. |
| `after-board-deleted.png` | The board after the second press: the modal is closed and RR-588 has left In progress. |
| `after-delete-from-board.mp4` | 12 s clip: the modal opens, the first press arms "Confirm?", the second deletes, the modal closes and RR-588 leaves its column while RR-587 moves up. |

The stills come from a throwaway XCTest harness that hosts the real views with an RR-588-like fixture. The "before" stills were rendered from the base commit's sources. The clip is a Relay Vision recording of the harness window, cropped to that window; the harness clicks with synthetic mouse events. None of it is a capture of the running app, and the harness was not committed.
