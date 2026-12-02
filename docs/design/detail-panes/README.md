# Detail panes: one scroll view (RR-595)

The History ticket detail and the Note taker note detail each had a small scroll box above the "Ask about this" chat, so two scroll views were stacked in one pane. Each pane now has one: the chat, filling the pane below the header.

| Pane | Before | After |
|------|--------|-------|
| History | The ticket's raw Markdown (YAML frontmatter in monospace), dependencies and attachments in a 120–280 pt scroll box above the chat | Header (id, title), then **View ticket**, Restore and Reopen in Backlog, then the chat |
| Note taker | Title, actions, then a "Summary" section pinned above the chat, scrolling on its own when long | Title with the summary directly under it (no heading, up to five lines), then **View note** and the other actions, then the chat |

- **View ticket** opens the board's ticket modal (`ProgramTicketDetailPanel`) for the archived ticket. It is read from the archive's verified text and shows the usual metadata, Description and Acceptance criteria. An archived ticket has no file or board place, so the modal hides Edit, Delete, Reveal in Finder and Follow-ups. Unsatisfied dependencies appear as "Waiting on".
- **View note** opens the note's full summary and transcript in the same modal chrome (`programTicketPanelChrome`).
- Escape, a click on the backdrop, the close button and a tab switch close either modal. Both also close when their ticket or note stops being the open one.
- The chat keeps the standard list fade (`RelayFadingScrollView`, `RelayScrollEdgeFade`), which now runs the full height of the pane. No new tokens or components: the modals reuse `ProgramBoardModalLayer`, `ProgramTicketDetailPanel`, `ProgramDetailSection` and `BoardOverlayScrollView`.

## Stills

`N-<view>-before.png` and `-after.png`, from a throwaway XCTest harness that mounts the real `ProgramBoardOverlayView` in a `BoardOverlayPanel` with fixture data (one archived ticket, one note, ten questions and answers) and draws it with `cacheDisplay`. They are renders of the real views, not screenshots of the running app. The harness was not committed.

1. History detail at rest. 2. History after scrolling the chat to its top. 3. View ticket. 4. Note detail at rest. 5. Note after scrolling the chat to its top. 6. View note.

## Frame timings

The same harness sends 120 real scroll-wheel events (12 pt each, 60 up and 60 down) to the chat. For each one it times event handling plus a forced layout and display of the whole window.

| Pane | p50 | p95 | max | events over 16.7 ms |
|------|-----|-----|-----|---------------------|
| History, before | 46.5 ms | 127.8 ms | 282.8 ms | 84 / 120 |
| History, after | 38.2 ms | 120.6 ms | 161.8 ms | 86 / 120 |
| Note, before | 55.1 ms | 106.4 ms | 158.8 ms | 97 / 120 |
| Note, after | 40.5 ms | 103.8 ms | 148.8 ms | 89 / 120 |

These are **not** on-screen frame rates. Both runs were taken with the Mac at a load average of 60–100 while other builds ran, and every sample forces a synchronous redraw of the whole Workspace window. Read them only as a before/after comparison under the same conditions. There, the median cost per scroll step fell by about a sixth (History) and a quarter (Note), and the worst History step fell from 283 ms to 162 ms. An Instruments trace on an idle Mac is still needed to confirm a steady 120 Hz in the running app.
