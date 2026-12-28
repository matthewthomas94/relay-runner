# Relay Remote tab edge swipe (RR-602)

A swipe in from a screen edge moves one tab along the tab bar's order (Agents, Workspace, Notetaker, Settings):

- In from the **right** edge: one tab right (Agents to Workspace, Workspace to Notetaker, Notetaker to Settings).
- In from the **left** edge: one tab left (Settings to Notetaker, Notetaker to Workspace, Workspace to Agents).
- Nothing starts at the ends of the row: there is no left swipe on Agents and no right swipe on Settings.

While the finger is down, the pages and the tab bar's pill follow it. When the finger lifts, the swipe commits if it has passed halfway once 0.2 s of its speed is added, so a quick fling commits early and a flick back cancels. A commit plays a light haptic and finishes on the tab bar's own animation (`RelayMotion.move`), carrying on from where the finger stopped. A cancelled swipe slides back to where it started. With Reduce Motion nothing follows the finger, and a committed swipe crossfades, as a tap on the tab bar does.

The logic is `TabEdgeSwipe`, the gesture is `TabEdgeSwipeGesture` (`ios/RelayRemote/MainApp/TabEdgeSwipe.swift`), and `MainTabView.followEdgeSwipe` applies it. `TabEdgeSwipeTests` covers the targets, the tracking and the commit rule.

## Coexisting with other gestures

The gesture is a `UIScreenEdgePanGestureRecognizer`, so it only starts when the finger lands at the screen's very edge. Everywhere else on the screen, the other gestures behave as they did before:

- **Horizontal scrollers** (the agent strip, the project tabs) wait for it to fail when a touch starts at the edge, so the two never move together. A touch that starts anywhere else scrolls them as before.
- **System back swipes:** any other screen-edge recogniser, such as a pushed view's back swipe, runs first. The app has no pushed views today.
- **Text:** touches on a text field or text view being edited or selected are left to the text.
- **Sheets and modals:** the gesture is off while the ticket modal or a note is up. Full-screen covers, such as the media viewer, are presented above the tab view, so the gesture is not under them.

## Recording

[edge-swipes.mp4](edge-swipes.mp4) is a Debug simulator recording made with `--stage=app --agents-sample=ready --workspace-sample=list --sample-settings --edge-swipes=2`. The simulator cannot make a touch on its own, so `--edge-swipes` plays a scripted finger through the same handler (`followEdgeSwipe`) that the recogniser drives. The recording shows, in order:

1. A swipe from the right edge on Agents that stops a third of the way and is let go, so it slides back.
2. Right-edge swipes from Agents to Workspace, then from Workspace to Settings.
3. Left-edge swipes from Settings to Workspace, then from Workspace to Agents.

The real touch path, the haptic and the gestures listed above still need a check by hand on the iPhone with a Release build.
