# Relay Remote: App Review information

For App Store Connect › Relay Remote › 1.0 › App Review Information. Nothing has been submitted.

## Fields

| Field | Value |
| --- | --- |
| Sign-in required | **No** (uncheck it). The app has no account; it pairs with a Mac instead. |
| Contact first and last name | **User to fill in.** |
| Contact phone | **User to fill in.** |
| Contact email | **User to fill in**, the same <CONTACT EMAIL> as the support page or a reviewer-only address. |
| Attachment | The demo video (see below). |

## Notes (paste into "Notes", at most 4,000 characters)

```text
Relay Remote is the iPhone companion to Relay Runner, a Mac app that runs voice-driven coding agents (Claude Code or OpenAI Codex, signed in with the user's own subscription). The iPhone app does nothing without a paired Mac: there is no account, no server and no content of its own. Everything it shows comes from the user's Mac over SSH.

WHAT YOU WILL SEE WITHOUT A MAC
1. A short animated introduction.
2. Permission steps for microphone, local network, camera and notifications. Each can be allowed or skipped.
3. "Now let's pair with your Mac" with a Scan pairing code button. The scanner also offers Paste code. Any code that did not come from Relay Runner shows "That isn't a Relay Remote pairing code." The app cannot go further without a Mac, by design: there is no offline or demo mode, because every screen after this shows the Mac's agents, tickets and settings.

The attached video shows the app paired with a Mac running Relay Runner: pairing, talking to an agent, the reply, the Workspace and Settings.

HOW PAIRING WORKS
- The Mac runs Relay Runner with Remote Login (macOS's built-in SSH server) turned on in System Settings > General > Sharing.
- In Relay Runner > Settings > Relay Remote > Pair a Device, the Mac shows a one-time QR code that expires after 10 minutes.
- The iPhone scans it, shows the Mac's name and fingerprint, and the user chooses Allow on the Mac.
- The Mac adds the iPhone's key to authorized_keys, restricted to Relay Runner's helper (no shell). The phone pins the Mac's host key and refuses any other.
- At home the phone finds the Mac with Bonjour; away from home it connects through Tailscale if the user has it on both devices. No traffic goes through any server of ours.

PERMISSIONS
- Microphone: what the user says to an agent is transcribed on the iPhone and sent to the user's Mac as text. Start Notetaker on the Notetaker tab records a meeting; when the user saves it, the recording is sent to the user's Mac, which makes the note.
- Local network: finding and connecting to the Mac.
- Camera: scanning the pairing code.
- Notifications: optional local notifications for replies while the app is in the background. No push service.
- Photos (add only): saving media an agent sent, when the user taps Save to Photos.

BACKGROUND AUDIO
UIBackgroundModes includes audio so a note the user is recording goes on when the screen locks, so a reply that is being read aloud finishes when the screen locks, and so the optional Background playback and Reply notifications settings (both user-enabled in Settings > Voice) can keep the connection to the Mac open and speak replies while the app is in the background. With both settings off, the app does not stay active in the background.

SPEECH MODEL DOWNLOAD
With the default Phonon 2 recognizer, the app downloads its on-device speech model (about 360 MB) once from Hugging Face after pairing. Apple's on-device recognizer is used until it is ready, or instead of it if the user chooses Apple in Settings.

Relay Runner for Mac can be downloaded from <RELAY RUNNER DOWNLOAD URL> if you would like to pair a Mac yourself; its agents need a Claude or ChatGPT subscription signed in on that Mac.
```

2,959 / 4,000 characters.

## Demo video

Attach a screen recording to the App Review Information section, or link it in the notes. Apple asks for one when an app needs hardware or a setup the reviewer may not have ([App Review Guidelines 2.1](https://developer.apple.com/app-store/review/guidelines/#app-completeness)).

The existing video is `relay-remote-demo/relay-remote-demo.mp4` in the general-tasks folder (`~/Library/Application Support/relay-runner/general-tasks/`). It was checked on 4 December 2026 and is **not accurate enough to attach as it is**:

- It is a 58-second Simulator walkthrough of the app's built-in sample screens (1206 × 2882, captioned), not the app paired with a real Mac. It never shows a real pairing, a real Mac or a reply arriving from one, which is what a reviewer needs to see.
- The UI has changed since it was made on 28 November: the message box now has an attach button, and Settings now has Speech Recognition (Phonon 2 or Apple), Action Button Agent and Background playback, none of which appear.
- Its sample data includes the names of two of the user's own projects on the Workspace screen.

**Recommendation:** record a new video on an iPhone with the current build (Release, from TestFlight), about 1 to 2 minutes, showing: Relay Runner on the Mac with Remote Login on; Pair a Device on the Mac and scanning the code on the phone; Allow on the Mac; holding to talk to an agent and the spoken reply; the Workspace and a ticket; Settings. Use a Mac and project with nothing private on screen. iOS Control Center's Screen Recording captures the phone; a second recording or a short clip of the Mac covers the Mac side. Upload it as the attachment, or host it and put the link in the notes.
