# Standard hovers (RR-587)

The shimmering dot hovers in the Workspace and Settings are replaced with the app's existing hover fills. No new tokens.

| # | Site | Hover now |
|---|------|-----------|
| 1 | Workspace tab strip | `BoardDarkSurfaceStyle.cardActiveFill` |
| 2 | Project rows (sidebar) | `cardActiveFill` (same as the tabs) |
| 3 | Settings sidebar rows | `cardActiveFill` (same as the tabs) |
| 4 | Segmented picker, selected segment | `BoardDarkSurfaceStyle.hoverFill` over the selection highlight |
| 5 | Dropdown menu, highlighted option | `cardActiveFill` |
| 6 | Switch track | off: neutral-5 (was neutral-4); on: `primaryActionHoverFill` (was neutral-10 at 72%) |
| 7 | Slider fill | `primaryActionHoverFill` while hovered or dragged (was neutral-10 at 72%) |

Each fade uses `RelayMotion.hover` and is instant under Reduce Motion. Selected items keep their selected fill. The skeleton loaders, the session wheel, onboarding and the modal dot-matrix backdrop are unchanged.

## Stills

`N-<site>-rest.png`, `-before.png` (the dots field over the rest control, `FluxDotsView` at full presence) and `-after.png` (the new hover). They come from a throwaway XCTest harness that draws each control's shape with the same tokens on the shell's black; they are composites, not captures of the running app. The harness was not committed.
