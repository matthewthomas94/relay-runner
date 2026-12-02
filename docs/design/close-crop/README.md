# Workspace close crops its content to the surface (RR-596)

While the Workspace closes into the notch, the dark surface lifts and narrows.
Before this change the content inside it, still fading and blurring out, kept
drawing at full size below and outside the shrinking surface.

The hosted content now sits in a clip view that follows the reveal surface's
animated frame on every tick (`BoardRevealContainerView` in
`Sources/relay-runner/Board/BoardRevealTransition.swift`). While the surface
moves, the clip rounds its bottom corners as the surface does; at rest it is a
plain rectangle. The open is clipped the same way. Fade, blur, scale and the
0.5 s `WorkspaceMotion` timing are unchanged.

## How these were captured

A throwaway XCTest harness (not committed) ran in its own `xctest` process from
a separate debug build; the user's Relay Runner was never quit or relaunched. It
put a docked `BoardOverlayPanel` with a `BoardRevealContainerView` under the
notch, filled it with bright stand-in cards and an "Ask about all your notes"
bar, and opened and closed it three times over a plain grey backdrop window.
Relay Vision recorded the display at 30 fps (2000 px wide; the clips here are
scaled to 1000 px).

- `after-real-speed.mp4`: three opens and closes at normal speed.
- `after-slowed-content.mp4`: the same, with the container layer's
  `speed` at 0.25. That slows only the layer-driven content fade, blur and
  scale. The surface runs on its own timer at normal speed, so the content is
  still showing while the surface lifts. The crop is then easy to see.
- `after-close-frames-real-speed.png`: close frames 200 to 217 of the
  real-speed recording.
- `after-close-frames-slowed-content.png`: close frames 184 to 201 of the
  slowed recording. In frames 190 to 193 the surface has lifted to about a
  quarter of its height while the cards are still visible, and they are cut
  off at its rounded bottom edge.
- `after-close-mid-lift-cropped.png`: frame 191 at a larger size.
- `after-open-frames-slowed-content.png`: open frames 76 to 93. The content
  arrives only once the surface has opened.

## Frame-by-frame check

Every recorded frame of both runs (381 real-speed frames and 558 slowed frames,
each covering three opens and three closes) was checked by script. The script
found the surface's bottom edge, then compared everything below it with a frame
of the bare backdrop. No frame showed content outside the surface. The only
differences were the surface's own black full-width strip, held for a few
frames before it narrowed, and the live app's notch label above the backdrop.

The machine was under heavy load (a load average of about 45 to 60) during the
capture, so the real-speed surface motion skips frames. That is a
capture-time effect, not a change in the motion.
