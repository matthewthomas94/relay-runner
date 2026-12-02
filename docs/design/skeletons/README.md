# Skeleton loaders against today's UI (RR-604)

Every skeleton is built only from the dot-matrix bones: filled bones are shimmering dots (`SkeletonLoaderView` / `FluxDots` on the Mac, `SkeletonField` / `SkeletonLine` on the phone) and outlines are the faint solid edges. The shimmer, timing, colours and the hand-off from skeleton to content are unchanged.

## What changed

**History coverage (Mac).** History now does what the Note taker does. Until the first list arrives, one skeleton (`.history`) covers the whole tab: the list panel (title, search, archived tickets) and the chat panel (project picker, hint, composer). It replaces the list-only `.historyList` skeleton, which is gone. The dim-plus-spinner overlay while History refreshes is gone too; the list only dims. Opening an archived ticket no longer shows a spinner and "Opening ticket…": a skeleton of the ticket's chat (`.chat`) stands in until the ticket text has loaded. `WorkspaceHistoryView.loadingLayout` and `.openingLayout` name the two layouts, and `WorkspaceHistoryTests.testHistoryLoadsBehindFullSkeletonsWithoutASpinner` mounts the view and checks them.

**Gaps closed.**
- Note taker: opening a note showed a spinner and "Opening note…". It now shows the same `.chat` skeleton.
- Relay Remote: the Workspace tab's "Retrying now" banner showed a spinner in its icon's place. It now shows a 24 pt dot bone.

**Accuracy pass.**

| Layout | Was | Now |
|---|---|---|
| Mac `.board` | Projects drawn as tall project cards; a 24 pt square on every column header | Projects drawn as rows (icon, name, Finder button) from the list's top offset; Add project and Start split buttons on Projects and Done, a 36 pt add button on each lane; ticket cards are an id over a one- or two-line title, 83 or 103 pt tall |
| Mac `.notes` | The open note's title and paragraphs; search field without its button | Start Notetaker over the library chat's hint and composer; search field and button; note cards with number, date and title at their real heights |
| Mac `.history` | 330 pt list with an archive-policy paragraph and badge lines, beside a placeholder icon | The Note taker's two panels: "Workspace History", search and button, ticket cards (id, status, title) at their real heights; project picker over the history chat |
| Mac `.chat` | (new) | Hint centred over the composer and send button |
| Mac `.settings` | One pane with a footer action, and a single agent card | The categories panel (rows placed like the board's project rows), the settings panel (label-left, control-right rows, save status in the footer), and the 2×2 agent cards (name, Work style picker, orb) |
| Mac `.terminal` | Welcome box, output lines, prompt box | Unchanged |
| Phone Workspace | Lane headings only; shorter cards; no project tabs | Lane headings with their counts; cards at the list's height; the project tabs' container above the tab bar; pinned to the top so a short screen never re-centres it |
| Phone ticket | Heading, paragraph, heading, list | Same shape, spaced like the rendered Markdown (paragraph under its heading, list items indented 28 pt and a line apart) |

## Stills

Mac stills come from a throwaway XCTest harness (not committed). It mounts the real `ProgramBoardOverlayView` in a `BoardOverlayPanel` at 1512 × 900 with fixture data and draws it with `cacheDisplay`. Because no view draws the skeleton's dot layers, the harness draws them over their place. It hides the skeleton's panel glass, which renders as a stale block offscreen, so the panels show their plain fill. Phone stills come from a Debug simulator build on an iPhone Air with the launch options shown. Neither used the installed Relay Runner.

| Surface | Skeleton | Loaded |
|---|---|---|
| Workspace board | ![](mac-board-skeleton.png) | ![](mac-board-loaded.png) |
| Note taker | ![](mac-notes-skeleton.png) | ![](mac-notes-loaded.png) |
| Note taker, opening a note | ![](mac-notes-opening-skeleton.png) | ![](mac-notes-opening-loaded.png) |
| History | ![](mac-history-skeleton.png) | ![](mac-history-loaded.png) |
| History, opening a ticket | ![](mac-history-opening-skeleton.png) | ![](mac-history-opening-loaded.png) |
| Phone Workspace (`--stage=app --tab=workspace --workspace-sample=loading` / `=list`) | ![](phone-workspace-skeleton.jpg) | ![](phone-workspace-loaded.jpg) |
| Phone ticket (`--workspace-sample=list --ticket-sample=loading` / `=short`) | ![](phone-ticket-skeleton.jpg) | ![](phone-ticket-loaded.jpg) |

`phone-workspace-retrying.jpg` (`--workspace-sample=stale`) shows the Retrying banner's dot bone.

## Not paired

- **Terminal.** Its loaded state is the provider CLI's own screen inside the embedded terminal, which the harness cannot render faithfully. `.terminal` is unchanged.
- **Settings.** `.settings` has no call site, since Settings has no loading state today. Mounting Settings needs a live `AppState`, which reads and writes the user's configuration and project registry, so it was not rendered. Its geometry comes from the Settings layout code (`SettingsContent`, `SettingsCategorySidebar`, `SettingsAgentCardLayout`), and `SkeletonLoaderTests.testSettingsSkeletonSketchesTheCategoriesSettingsAndAgentCards` checks it against those constants.
- **The Workspace top tabs** sit in the notch strip above the board skeleton's frame, as before.

## Spinners left in place

These show progress of an operation, not content loading, so they keep their system indicators: onboarding and installer setup steps, the Speech-to-Text row while the speech runtime is being prepared (Settings > Permissions), the Personal file storage busy indicator, and the phone's system pull-to-refresh control.
