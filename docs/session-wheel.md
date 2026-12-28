# Session wheel

A short, stationary **four-finger trackpad tap** toggles the wheel at the pointer.
The menu bar also has **Show Session Wheel**. The wheel remains open after the
fingers lift; selection requires a click. Tap again or click outside to dismiss.
Wheel actions and clicks in its gaps keep it open. Segments show only their icon.
Hovering a segment or an outer control names, in the notch, the action a click takes,
in one to three words (Open settings tab, Turn on autoplay, Keep Mac awake); a control
that cannot act names why (Agent starting). Nothing is drawn beside the pointer.
Near a display edge, the complete wheel and its outer controls move inside the usable
screen area.

The wheel has four segments, diagonal quadrants with the gaps between them running
vertically and horizontally through the centre (RR-615). Clockwise they are the session,
**Terminal**, at the top right, then **Settings** at the bottom right, **Notetaker** at
the bottom left and **Workspace** at the top left. Every icon stays upright. Terminal is drawn with the terminal icon: it opens Workspace on the
Agents tab and never starts a session. Its submenu is a ring of the four agents,
centred outside it, each cell showing only the agent's name: clicking a name starts a
stopped agent or switches to a running one. The wheel does not stop agents; Relay
App's `stop_agent` and the Workspace's terminal tabs do. There is no project picker,
project page, or **More sessions** slot: the one general session reaches every
registered project.

- Click the wheel's centre to close the wheel. Escape is consumed and does not
  close it.
- Click Workspace, Notetaker or Settings to open that Workspace tab, including
  when the Workspace is already open. The wheel stays open and above Workspace,
  even when a tab takes keyboard focus.
- Hover Workspace to reveal three icon-only controls, from top to bottom (RR-614):
  **New ticket** (square pen) opens the Workspace on Work with the lane header's
  create-ticket modal for the project it shows; **New project** (folder) and
  **Add project** (folder open) run the Workspace's own Create Project and Add
  Existing Project folder pickers. The notch names each in those words, which are
  also their VoiceOver names. New ticket is disabled while the Workspace has no
  project to create it in, the rule that hides the lane header's plus button. Each
  control closes the wheel first, since it hands off to a modal or folder picker.
- Hover Note Taker to reveal **Pause / Resume**, **Start / Save**, and **Cancel**,
  from left to right, on the same liquid submenu used for sessions. Start uses
  the session microphone icon and becomes the app's Save checkmark while recording
  or paused; Save stops, saves and transcribes the recording.
  Pause becomes a play icon for Resume while paused. The plain red X
  cancels the active note, deleting its draft and recording without saving or transcribing. Save uses
  the normal text colour. Cancel is disabled without an active recording, and
  can retry a pending cancellation; capture and save transitions disable the
  other unavailable controls. These controls reuse the
  app's recorder without another capture or provider process, and leave running
  agents alone (see [Agents during a note](#agents-during-a-note)). The wheel
  remains open throughout.
- Hover Settings to reveal, from the end nearest Terminal, **Voice input**,
  **Keep Awake**, **Autoplay** and **Remote mode**. Particle intensity is changed only in
  **Settings → Interface → Particle Field**.
- **Voice input** (RR-662) is what a recording listens to: **Voice** (a microphone),
  **Lip reading** (a camera) or **Both** (a person speaking). Each click goes on to the
  next one. It changes the same saved setting as
  **Settings → Transcription → TrueWhisper → Voice input**, through
  `VoiceInputSwitch`, so the two always agree. The icon is orange once voice input is in
  that choice, and the notch says so (*Voice only*, *Lip reading only* or
  *Full TrueWhisper*). Until then it is white, and the notch says what the choice waits for:
  - The lip-reading model's download (*Downloading model*), or the end of the recording
    running now (*After this recording*). Voice input stays as it was, and another click
    goes on to the next choice.
  - A warning icon when the download failed. The notch also says so when it happens.
    Coming round to the choice again tries again.
  - A raised hand when a choice made in Settings waits for the camera.

  When macOS has not asked for the camera, a click closes the wheel, which would cover
  the prompt, and macOS asks; the choice changes once it is allowed. When the camera is
  denied a click on Voice changes nothing and the notch says the camera is needed. A
  choice this Mac cannot hold is passed over. None is today: Both is offered on every
  Mac, see [Voice input from both](specs/voice-input-both.md). VoiceOver reads the
  choice as the tile's value, and the Settings segment has an action for each of the
  others.
- **Keep Awake** keeps the Mac awake, including idle periods and with the lid
  closed, until it is switched off or Relay Runner quits. While it is on and the lid
  is closed, the built-in display is dimmed to zero. It is the same control as
  **Settings → General → Startup → Keep Awake**, and it is never saved: every launch
  starts with it off. The first time, macOS asks you to allow Relay Runner's power
  helper once; later toggles and relaunches need no prompt. Its filled lightning bolt
  is white when off and the active tray icon's orange (#FF9502) when on. An hourglass
  means a change is pending, a raised hand means the helper is waiting for your
  approval (click to cancel), and a warning icon marks a failure.
  See [Keep Awake](#keep-awake).
- Hover the session (**Terminal**) to reveal its agents (RR-521). Relay Runner runs up
  to four fixed, named agents — **Puck**, **Isabella**, **George** and **Sky** — each
  with its own conversation. The submenu always holds exactly four segments, in that
  order clockwise (left to right above Terminal, from Puck to Sky),
  whether or not a session is running. RR-613: each segment shows only the agent's
  full name, centred, and is as narrow as the longest name and its padding allow; the
  ring is centred on the Terminal cell and reads one way round, so no name turns over
  between two agents. There is no plus or X, no Add control, and there are no
  Play / Replay, Record or Stop controls on the wheel.
  - Click a stopped agent's name to **start** it, resuming its last conversation, and
    make it the active agent. With no session running this is how the wheel starts a
    session. Starting does not open Workspace. While an agent is still starting,
    the notch names why another start must wait (*Agent starting*).
  - Click a running agent's name to **switch** to it: voice turns, replies and TTS go
    to it, and the notch confirms the switch.
  - Stopping an agent is not offered on the wheel. The tab strip's x, Command-W and
    Relay App's `stop_agent` stop one: its provider ends and its conversation is kept,
    so starting it again resumes where it left off.
  - A running agent's name uses the primary text colour, a stopped agent's is grey,
    and the active agent's is orange.
  - Hovering names the action in the notch: *Start Puck* or *Switch to Puck*; the
    active agent's name reads *Puck active*. Each segment is also one VoiceOver action
    on the session slot with the same wording (the active agent has none).
  - The four segments sit on the detached black backdrop, with the usual submenu
    corners and spacing.
  - Every agent action keeps the wheel open, and starting or switching agents does
    not close or replay the submenu.
  - Every other start names its agent too (RR-523): Start Session and the tab
    strip's "+" open an agent menu, and `start_session` requires `agent`. Only a
    Relay Remote start without `agent` and the double-tap session prompt start the
    most recently active agent, or Puck if none has run. The conversation saved before agents existed is Puck's.
- Click **Agents** to open Workspace on the Agents tab, whether or not a session
  is running; with none running it shows its normal empty state. Its VoiceOver label
  names the active agent. The wheel stays open.

The UI uses the workspace cards' shared dark fills, hover and selection treatment,
and subtle borders, with Bai Jamjuree typography and purple session dots. Agent labels
and control icons use the primary text color. The wheel has
no outer border. Segments use consistent 8-point spacing between their straight
edges, around the center and outer perimeter. The 34-point-deep outer
controls follow the wheel's tangent, keeping their icons upright on
the lower half, with each icon centered inside its segment. Main
wedges use Relay's 14-point card corners; submenu segments use its 6-point control
corners. Changing center content retains its existing wheel
transitions, including Reduce Motion and increased contrast handling.
The active submenu has a detached solid black
backdrop, separated from the wheel by an 8-point gap. It follows the controls'
arc, side edges, and corners with 8-point padding. On hover, this backdrop grows
out of the main disc as a joined liquid surface, then separates into its detached
resting shape. Leaving reverses the morph. The disc and emerging submenu share a
blur-and-alpha-threshold silhouette beneath the unfiltered controls. One native
spring drives the surface and controls together, reverses from its current position
and velocity, and lets an outgoing slot merge back while another opens. Controls
emerge from behind the disc and become clickable as they settle outside it;
agent changes do not restart the submenu entrance.
Reduce Motion fades the submenu in its final position without merging, travel,
or blur. Hover stays active across
the gap so the controls remain reachable.

Reduce Motion holds the four-dot glyph at rest and crossfades between the glyph,
X and Back arrow instead of morphing.

## Agents during a note

Starting a note, from the wheel, the Notetaker tab or Relay App, leaves agents, their
turns in progress and Relay Remote running (RR-674). Agents can be started, switched and
stopped as usual, from the Mac or the phone. Until the note is saved or cancelled:

- **Nothing is spoken.** Replies show in the chats, and the notch takes turns between
  *Taking notes* and *Response ready*. Afterwards they wait for Play.
- **The note has the Mac's microphone.** A command or dictation in progress is finished
  and sent first. After that a record key, the menu's recording control and tap to talk
  are refused with *Finish notes first*. Typing in the chat and talking from the phone
  still work.
- **Double-tap Option pauses and resumes the note** instead of playing a reply, and
  double-tap Control does nothing. Double-tap Shift still opens the Workspace, and
  Shift-Option and Shift-Control still switch agents.

Voice input works again as soon as the note's recording has stopped, while it is still
being transcribed, and after a note that could not start.

## Keep Awake

Keep Awake needs two protections to keep media playing with the lid closed:

- Named `PreventUserIdleSystemSleep` and `PreventUserIdleDisplaySleep` IOKit
  assertions, held for as long as it is on. They stop idle system and display sleep.
  Relay holds both before it reports on; if either cannot be created, Keep Awake
  stays off. Holding the display assertion matches Vorssaint's default.
- `pmset -a disablesleep 1`. Closing the lid ignores assertions, so this
  system-wide override is what prevents clamshell sleep.

Before turning it on, Relay reads `pmset -g`. If another app has already disabled
sleep, Relay holds its assertions and never changes or resets that setting. It
reports the external state instead of claiming it changed sleep. While on, Relay
re-reads `pmset -g` every five seconds. An unreadable read is ignored. If sleep has
been re-enabled, whether the override was another app's or Relay's own, Relay shows
the pending state and takes the override back through its helper, without a prompt.
Once taken, Relay owns the override and restores it when switched off. A failed
takeover turns Keep Awake off with an explanation instead of leaving a false on state.

### Power helper and first-time approval

Relay changes the override only through its power helper, `relay-power-helper`, a
launchd daemon packaged in the app at `Contents/Library/LaunchDaemons/` and
registered with `SMAppService`. The first time you turn Keep Awake on, Relay
registers the helper and opens **System Settings → General → Login Items**.
Turn on **Relay Runner** under **Allow in the Background** and authenticate once.
Meanwhile the wheel shows a raised hand and Settings shows **Cancel Keep Awake**. Relay waits up to
two minutes and finishes turning on as soon as you allow it. Otherwise Keep Awake
turns off and says where to allow it. After that, switching Keep Awake on and off and relaunching
Relay Runner reuse the approval with no password prompt. macOS can still remove it.
Turning Relay Runner off in Login Items, a copy signed with a different identity, or
a macOS policy change brings back the approval step, or an explicit "helper
missing" or "not responding" message. Relay never falls back to administrator
scripts, stores a password, or installs a sudoers rule.

Before its first registration, macOS reports the helper as not found, the same
status it gives one absent from the app. Relay registers it only after checking that
the app contains the helper's launchd plist and the executable it names. It calls the
helper missing only when they are absent. When macOS refuses the registration, the
message includes its `SMAppService` error, and the log records the status change.

The helper exposes only four fixed requests: hello, hold the override, release it,
and restore a leftover. None takes a command, path, pid, or power key. It runs only
`/usr/bin/pmset -g` and `/usr/bin/pmset -a disablesleep 0|1`, each with a deadline.
Both sides check code signatures with XPC code-signing requirements, which use the
peer's audit token. The helper accepts only Relay Runner's Developer ID identity
(`com.relayrunner.app`, team `QK9K4AQRNH`) and refuses extra connections. The app
trusts replies only from `com.relayrunner.app.power-helper` with the same team, and
sends a change only on a connection that has already answered. A stuck request times
out and drops its connection. Changes are serialized on one queue.

The override is bound to the app's connection, so it cannot outlast the app. Switching off releases it. Quitting,
crashing, or an update relaunch closes the connection, and the helper restores the
sleep setting it disabled once no Relay connection holds it. The helper records its
ownership in a root-owned file under
`/Library/Application Support/com.relayrunner.app.power-helper/` before changing
anything. launchd also starts it at boot, so it undoes a change left by a helper crash or
power loss. It exits when idle; the registration stays installed across toggles and
relaunches, while the protection itself always ends at quit.

The app writes its own recovery record under
`~/Library/Application Support/relay-runner/` before asking the helper to disable sleep. It clears the record
only after `pmset -g` confirms sleep was restored. Quit closes the connection and
still reads `pmset -g` for up to two seconds before clearing the record. If
restoration cannot be confirmed, or a record survives into the next launch while
sleep is still disabled, Keep Awake shows **Restore sleep**, which asks the helper
to restore it. Relay never re-enables Keep Awake automatically. A lease left by an
earlier build's administrator-approved watchdog is removed at launch, so that
watchdog restores sleep as before.

### Closed-lid dimming

While Keep Awake is actually on, Relay watches the lid through `IOPMrootDomain`'s
`AppleClamshellState` and re-checks it every five seconds. When the lid is closed,
including when Keep Awake turns on with the lid already closed, Relay reads the
built-in display's brightness, records it, and sets only that display to zero. Repeated
close notifications keep the captured value. Opening the lid, turning Keep Awake
off, a failed or lost Keep Awake, quitting, or an update relaunch restores it,
retrying for a few seconds after the lid opens. External displays are never touched.
Lid events during a pending change do nothing until Keep Awake is confirmed on.
An unreadable brightness or lid state leaves the display unchanged. A brightness
left at zero by a crash is restored at the next launch. Dimming
never means sleeping: both assertions and the sleep override stay in place, so
playback continues. Brightness uses DisplayServices, the system framework behind
the brightness keys. If it is unavailable, Keep Awake works without dimming.

The behavior was compared with
[Vorssaint's KeepAwakeManager at commit 5d1ffa07](https://github.com/vorssaint/vorssaint-utils/blob/5d1ffa07c83665c83123fdf734a70843cd1f8771/Sources/Vorssaint/Services/KeepAwakeManager.swift)
and its display services (ownership recorded before mutation, serialized enable and
restore, restoration at quit, independent system and display assertions, and
lid-gated dimming of only the built-in panel with a recorded restore). Relay replaces Vorssaint's
sudoers setup with an approved, connection-bound helper; no source is vendored.
Vorssaint also requests sleep after restoring while the lid is already closed; that
cleanup step is not part of this control.

The icon transitions use `RelayMotion`'s change duration (about 225 ms). Off and on
share the filled bolt, so only its colour eases. Other changes contract and fade the
old symbol, then expand the new one, without overlap, and retarget if the state
changes mid-swap. Nothing loops while a state rests. Reduce Motion keeps the fades
and colour change without scale or blur.

## Input and lifecycle

**Settings → General → Session wheel → Wheel haptics** is on by default. On a
Force Touch trackpad, moving into an enabled cell, center, or submenu control gives
a firm generic pulse; accepted actions give the same generic confirmation. Hover ticks have an
80 ms cooldown and do not repeat while staying on a control. Gaps, disabled
controls, background refreshes, and opening under a stationary pointer stay silent.
Feedback uses the current macOS haptic performer and respects system preferences;
macOS may suppress it when fingers are off the trackpad. The four-finger gesture's
timing is unchanged, and there is no delayed opening pulse.

Global trackpad contacts are read through the optional macOS
`MultitouchSupport` framework, loaded dynamically. If its required symbols are
unavailable, the menu-bar entry remains usable. The reader rejects swipes,
pinches, holds, clicks, extra fingers, and invalid contact records. It does not
intercept normal OS gestures. Trackpads are rediscovered after sleep, user-session
changes, and connection changes. App shutdown and update relaunch stop the reader;
sleep and screen changes dismiss an open wheel.

The reference behavior was inspected in
[Vorssaint at commit 5d1ffa07](https://github.com/vorssaint/vorssaint-utils/tree/5d1ffa07c83665c83123fdf734a70843cd1f8771/Sources/Vorssaint/Services/RadialMenu)
and its adjacent MiddleClick service. Relay's implementation is written for its
own session lifecycle and design system; no Vorssaint source files are vendored.
The submenu morph draws the wheel and its submenus as one shared silhouette: a
SwiftUI Canvas blurs the shapes together and an alpha threshold cuts them back to a
hard edge, driven by native interruptible springs. The interactive controls keep
Relay's own styling.

## Verification

Run the focused checks with:

```sh
env -u SDKROOT swift test --filter 'FourFingerTapGestureTests|SessionWheelTests|SessionWheelHapticsTests|SessionWheelMotionTests|MeetingNoteCoordinatorTests|ProgramBoardOverlayControllerTests|SessionVoicePlaybackTests|STT|VoiceBridgeFocusTests|CapsLockGestureTests'
```

Run `KeepAwakeControllerTests|KeepAwakePowerHelperTests|ConfigManagerTests|GeneralConfigTests`
for Keep Awake, and `VoiceInputSwitchTests|LipReadingModelInstallTests|TrueWhisperSettingsTests`
for voice input. Keep Awake tests use an in-memory pmset, helper
registration, lid, and display. The helper tests run its real XPC service on an
in-process anonymous listener. They cover peer rejection, connection limits, leases
released on disconnect, bounded replies, and approval reuse, denial and revocation.
No test registers the helper, shows a prompt, runs as root, or changes this Mac's
power settings or brightness. `python3 -m unittest discover -s tests -p
'test_app_signing.py'` checks the packaged helper's launchd metadata and signing
checks. `scripts/build-dmg.sh` runs `app_signing.py check-helper` on every build,
and verifies the helper's Developer ID requirement on signed builds.

Set `RELAY_WHEEL_RENDER_DIR` to an output directory to export SwiftUI previews
from `SessionWheelTests.testWheelRendering`, including the `settings-*`, `agents-*` and `workspace-*` states (`agents-mockup` matches the RR-521 mockup; `wheel-closed`, `agents-two-running` and `workspace-submenu` are RR-614's evidence). The motion tests also export each
submenu's liquid keyframes and a GIF sampled from the native hover/reversal spring.
Tests use fake capture and temporary
spools; they do not open the microphone or send commands to live sessions.

Installed-app checks still require a physical trackpad and live sessions: open
and dismiss across displays, reject swipes and pinches, navigate to every outer
control, start each agent from its plus with and without a session running, switch
agents, stop them from their X and start them again to check each resumes its own conversation
with each provider, and repeat after
sleep or reconnecting a trackpad. Pick each voice
input choice, also during a recording, and check that Settings shows the same one.
Keep Awake requires its own manual checks on the installed app. Automated tests and
rendered fixtures cover the controller, helper, and dimmer with fakes. They do not
establish the macOS approval, privileged, closed-lid, brightness, or audible outcomes.
These physical checks are pending the user's verification, including RR-436's closed-lid
playback retest:

1. Quit Vorssaint, or turn its Keep Awake off, and confirm `pmset -g` shows
   `SleepDisabled 0`.
2. Approve once: turn on Keep Awake from the wheel. System Settings opens at Login
   Items; allow **Relay Runner** in the background. The raised hand becomes an orange
   bolt without another prompt.
3. Confirm `pmset -g` shows `SleepDisabled 1`, and
   `pmset -g assertions | grep "Keep Awake is on in Relay Runner"` lists both
   `PreventUserIdleSystemSleep` and `PreventUserIdleDisplaySleep`.
4. Cycle the toggle off and on twice. No password or approval prompt appears, and
   `SleepDisabled` follows each change.
5. Quit and relaunch Relay Runner, then repeat step 4. There is still no prompt.
6. With Keep Awake on, play a video and close the lid for at least 30 seconds. The
   built-in display stays dark (brightness zero) and playback continues. Reopen the
   lid: the previous brightness returns and playback has continued throughout.
7. Turn Keep Awake off: both assertions disappear and `SleepDisabled` returns to `0`.
   Turn it on again and quit Relay Runner; the result must be the same, and the
   brightness must be unchanged.

Also force-quit while it is on; `SleepDisabled` must return to `0`. Turn Relay
Runner off in Login Items and activate Keep Awake. It must ask for approval again
rather than report on.
