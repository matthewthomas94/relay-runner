# Mac dropdowns (RR-598)

Every Mac dropdown is drawn by `SettingsDropdownPresenter`: the `SettingsMenuPicker` selects (Settings, onboarding, History's project menu and the ticket panel's pickers), the agent work-style menu, Add project, the project icon picker, the terminal tab strip's "+" and the Terminal tab's Start chooser. All of them get the changes below. No new tokens.

| | Before | After |
|---|---|---|
| Closed Settings field under the pointer | No change: the field tracked hover but drew nothing | Lightens with neutral-4 at the secondary buttons' hover opacity (`SettingsActionPresentation.neutralFillOpacity`) |
| Open menu | `cardFill` (flat grey), radius s for selects, and the system window shadow, which draws a hard, square outline around a borderless panel | The floating glass the dialogs use: `BoardDarkSurfaceBackground(floating: true)` (panel fill over the frosted desktop, soft `glassRim`), `floatingPanelCornerRadius`, and the kit's `.m` shadow drawn inside the panel |
| Open | Fades and scales from the panel's centre | Fades, sharpens and grows from the edge that faces the trigger, under the trigger's centre (`RelayWindowMotion.present(_:origin:)`) |
| Reopened before the exit ends | A second panel opens while the first stays behind, blurred | The same panel turns around from where it is; a window still easing out no longer counts as already visible |
| Trigger disappears while open (Start turns into End when an agent starts) | The panel is removed at once | The panel eases out |
| Reduce Motion | Fade | Fade (the scale and blur drop out, as before) |

## Files

- `1-closed-controls-rest.png`, `1-settings-field-hover-after.png`: the Settings field and the Start button at rest, then with the pointer over the field. A throwaway XCTest renders the real controls offscreen and drives the pointer through their tracking areas.
- `2-settings-menu-{before,after}.png`, `3-terminal-chooser-{before,after}.png`, `4-reopen-mid-exit-{before,after}.png`: frames from screen recordings of a throwaway harness window. The window contains the real `SettingsMenuPicker` and `ProgramSessionPrimaryButton` (the Terminal tab's Start chooser) over a bright backdrop so the glass shows. The caption is the harness's current step. In `4-…-before` the hard square edge of the system shadow shows around the leftover blurred panel.
- `terminal-chooser-{before,after}.mp4`: the Start chooser opened, then closed and reopened twice in quick succession. The after clip continues: choose an agent (the menu eases out as Start becomes End), End, open again, then click outside.

The harness and the render test were not committed. Neither capture used the installed Relay Runner.

## Caveat

While the screen was being recorded on a heavily loaded machine, the harness sometimes stalled for many seconds right after an agent was chosen. Its whole window froze, including the button's label swap. This happened with the old and the new code alike, and not in runs without recording, so these clips neither show nor claim a fix for it.
