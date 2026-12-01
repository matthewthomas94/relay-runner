# Onboarding in the detached Workspace window (RR-583)

Onboarding and the session-controls tutorial now use the Workspace's
detached window. They reveal from the notch in the docked surface, drop into
the same window (the glass shell, the window buttons, the drag bar and the
Workspace's first frame), and fly back under the notch before closing into
it. Steps, copy, the 72 pt keycaps and readiness gating are unchanged.

Both open on the display under the pointer and, like the Workspace since
RR-582, fly back under the notch of the display the pointer is on when the
close starts (else the window's display, else the built-in or main one).
The reveal-to-window sequence lives on `BoardOverlayPanel`, so the Workspace
and onboarding share it.

## Captures

Both sets were recorded on a 14-inch MacBook Pro display with Relay Vision.
A throwaway test harness held `OnboardingIntroController` on screen: the
agent-choice step, then the tutorial's recording step. It never touched the
running app or its onboarding flag files. Frames are cropped to the surface.

| Before (notch-attached) | After (detached window) |
| --- | --- |
| `before-1-agent-choice-notch.png` | `after-2-agent-choice-detached.png` |
| `before-2-tutorial-notch.png` | `after-3-tutorial-detached.png` |
| `before-reveal.mp4` | `after-reveal-and-detach.mp4` |

`after-1-docked-reveal.png` shows the reveal's first stage, the docked
surface under the notch, just before the window drops.

## Window buttons

- **Close (red button):** closes setup for now, the way *Finish later*
  does. The window hides at once, as the Workspace's red button hides it.
  The started flag and resume step stay, so the menu bar and notch show
  *Finish setup* and reopen it at the first unfinished item. Command-W is
  not bound: the Workspace handles it in its own key monitor, and there is
  no app-wide Close menu item.
- **Minimise:** as in the Workspace. The window goes to the Dock, and the
  next step or close restores it first.
- **Full screen:** as in the Workspace. Closing or handing off to System
  Settings leaves full screen first, then docks.
