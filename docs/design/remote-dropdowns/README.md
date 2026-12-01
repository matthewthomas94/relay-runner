# Relay Remote glass dropdowns (RR-600)

Every dropdown in the iPhone app (the Settings choice rows and an agent's work style menu) used to open a system popover, with its pointer and callout. Each one now opens a glass menu that drops from its pill, as on the Mac:

- The glass panel (radius 12) sits 8 pt below the pill, or opens above it when there is more room above. Its leading edge lines up with the pill's, or its trailing edge for a pill in the right half of the screen. It is at least 200 pt wide and stays inside the screen. Past 360 pt the options scroll.
- Rows use the Mac's style: name leading, check trailing, and the Mac's highlighted-row fill while the finger is down. Choosing an option plays a light haptic.
- Motion is the Mac's popup motion: in over 0.2 s from 96% scale and a 12 pt blur, out over 0.16 s. With Reduce Motion it only fades.
- Any touch outside closes it. VoiceOver treats the open menu as modal, starts on the selected option, and closes it with the escape gesture.

The menu is drawn by `relayDropdownHost()` at the app's root (`ios/RelayRemote/DesignSystem/RelayDropdown.swift`), so it floats over scroll views and the tab bar. `DesignSystemTests.testDropdownMenuPlacement` covers where it goes.

Settings › Testing › Redo onboarding and its confirmation are gone, along with the model code only it used. Onboarding itself is unchanged.

## Stills

Debug simulator builds on an iPhone Air, opened with the launch options shown. The before shots are from `main` before RR-600, temporarily patched to use the same sample options and to open the menu on launch.

| | Before | After |
|---|---|---|
| Model menu (`--stage=app --tab=settings --sample-settings --scroll-bottom --open-dropdown=Model`) | ![](before-model-open.jpg) | ![](after-model-open.jpg) |
| Work style menu (`--stage=app --tab=agents --agents-sample=ready --open-dropdown="Work style"`) | ![](before-workstyle-open.jpg) | ![](after-workstyle-open.jpg) |
| End of Settings (`--stage=app --tab=settings --sample-settings --scroll-bottom`) | ![](before-settings-end.jpg) | ![](after-settings-end.jpg) |

`--open-dropdown=<title>` is a Debug-only launch option that opens the named dropdown 1.5 s after it appears. It does not scroll to the pill: if the pill is off screen, the menu opens beside a pill nobody can see.

The feel of the menu (touch, haptic, motion) still needs a check by hand on the iPhone with a Release build.
