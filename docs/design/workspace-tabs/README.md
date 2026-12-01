# Workspace top tabs (RR-591)

The tab strip is centred in the window and the top tabs get the shimmering dot hover back.

Stills come from a throwaway XCTest harness that renders `WorkspaceMenuBarStrip` on the shell's black (not committed). Names: `before-` (parent commit) and `after-`, `1` detached 1100 pt, `2` detached at the 900 pt minimum width, `3` docked under the notch at 1512 pt, `4` full screen (detached) at 1512 pt.

Note: the harness hosts the strip in a bare centred container, so the `before-` stills centre the whole row (buttons and tabs together); in the app the old strip was left-aligned after the buttons. The `after-` stills show the real change: tabs centred, window buttons pinned left, no overlap even at 900 pt.

`hover-dots-after.png`: `FluxDotsBackground(style: .standard)` behind a tab label, the hover the top tabs now use (other controls keep RR-587's plain fills).
