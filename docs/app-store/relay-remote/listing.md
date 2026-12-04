# Relay Remote: App Store listing (en-AU)

Draft for the 1.0 version of Relay Remote (`com.relayrunner.remote`, App Store Connect app 6840246957). Nothing here has been entered in App Store Connect. Each field sits in a fenced block so it can be copied exactly. The count after it is the number of characters in the block, spaces and line breaks included; every field is plain ASCII, so it equals the byte count too.

## Name

```text
Relay Remote
```

12 / 30 characters. Unchanged.

## Subtitle

```text
Talk to your Mac's AI agents
```

28 / 30 characters.

## Promotional text

```text
Hold to talk on your iPhone and Relay Runner's agents on your Mac get the request as text. Replies are read aloud on the phone. Needs Relay Runner running on a Mac.
```

164 / 170 characters. Promotional text can be changed later without a new review.

## Description

```text
Relay Remote is the iPhone companion to Relay Runner, the Mac app that runs voice-driven Claude and Codex coding agents. It does nothing on its own: you need a Mac running Relay Runner, with Remote Login turned on, that your iPhone can reach.

Talk to your agents from anywhere in the house
Hold to talk, or tap once to start and again to send. Your speech is transcribed on the iPhone and only the text goes to your Mac. Each of Relay Runner's four agents, Puck, Isabella, George and Sky, has its own chat, and a message to an agent that isn't running starts it.

Replies on the phone
While Remote mode is on, the phone does the listening and speaking and the Mac stays quiet. Replies are read aloud as they arrive, or queue them and play each one when you choose. Stop, replay and cancel are one tap away.

Keep up with the work
The Workspace tab lists the tickets on your Mac's Relay Runner board by project and status. Tap a ticket to read it.

Send and receive files
Attach photos or files for an agent to work with; they are saved on your Mac. Agents can send you screenshots, GIFs and screen recordings, which you can view, share or save to Photos.

Settings from the sofa
Change the agents' model, effort and sub-agent sizing, adjust speech speed, or stop every agent. Changes apply on the Mac.

Talk without opening the app
Start talking to the agent you choose from the Action button, Control Center, the Lock Screen, Shortcuts or Siri.

Private by design
Relay Remote connects straight to your Mac over SSH, using the Mac's built-in Remote Login. There is no Relay Remote account, cloud service or relay server in between. Pairing uses a one-time code shown on your Mac, you approve the iPhone on the Mac, and the phone checks your Mac's identity on every connection. The phone's key stays on the iPhone.

At home and away
On your home network the app finds your Mac automatically. Away from home it connects through Tailscale when it is installed and signed in on both the Mac and the iPhone.

Speech recognition
Choose Phonon 2, the same model Relay Runner uses on the Mac, or Apple's on-device recognizer. Phonon 2 is English only and is a one-time download of about 360 MB; Apple's recognizer is used until it is ready.

What you need
- A Mac running Relay Runner, with Remote Login turned on in System Settings
- The agents on your Mac signed in with your own Claude or ChatGPT subscription
- The Mac awake, with you logged in
- An iPhone on the same network as the Mac, or Tailscale on both for use away from home

Reply notifications and background playback keep working only while the app is still running in the background; nothing arrives after it has been closed or the phone restarts.
```

2,707 / 4,000 characters.

## Keywords

```text
voice,ai,agent,coding,developer,mac,ssh,speech,assistant,dictation,ticket,kanban,programming,talk
```

97 / 100 characters. Comma-separated without spaces, as Apple recommends. "Relay" and "Remote" are left out because the app name is already indexed. Third-party trademarks (Claude, Codex, ChatGPT, Tailscale) are left out of the keywords on purpose: guideline 2.3.7 rejects other companies' names there. The description names them only to state compatibility.

## Category

- **Primary: Developer Tools.** The app drives coding agents and shows a software project board, so the people who search for it browse Developer Tools.
- **Secondary: Productivity.** Voice requests to an assistant and the ticket overview also fit Productivity, where a less technical user would look.

## URLs and other fields

| Field | Value |
| --- | --- |
| Support URL | Where [`support.md`](support.md) is hosted. **User decision.** |
| Marketing URL (optional) | Relay Runner's public page, if there is one. Can be left empty. **User decision.** |
| Privacy Policy URL | Where [`privacy-policy.md`](privacy-policy.md) is hosted. **User decision.** |
| Copyright | `2026 <legal name>`. **User decision:** the person or company publishing the app. |
| Age rating | See [`age-rating.md`](age-rating.md). |
| App Privacy | See [`app-privacy.md`](app-privacy.md). |
| App Review notes | See [`review-notes.md`](review-notes.md). |

## Screenshots

Made from the Debug app in the iOS 26.2 Simulator with the app's built-in sample data (a made-up `trail-journal` project and a Mac named "Studio Mac"); nothing comes from a real Mac. Status bar set to 9:41, full battery. PNG, opaque RGB, portrait. Upload them in this order.

- 6.9" iPhone (iPhone 17 Pro Max), 1320 × 2868: [`screenshots/6.9-inch/`](screenshots/6.9-inch/)
- 6.5" iPhone (iPhone 14 Plus), 1284 × 2778: [`screenshots/6.5-inch/`](screenshots/6.5-inch/). Optional: App Store Connect scales the 6.9" set down when this is left out.

| File | Shows |
| --- | --- |
| `01-agent-chat.png` | George's chat: a request, the reply, a ticket the agent created and a new reply waiting to play, with the four agent tabs and the Play and Hold to talk controls. |
| `02-talk.png` | Holding to talk: the request is transcribed live into the message box, with Cancel and Release to send. |
| `03-workspace.png` | The Workspace tab: tickets from the Mac's board grouped In progress, Queued and Backlog, with the project filter. |
| `04-ticket.png` | A ticket opened from the Workspace: its status, agent and Markdown body. |
| `05-pairing.png` | Pairing: the Mac's name and fingerprint to compare with the Mac before allowing the phone. |
| `06-settings.png` | Settings: Remote mode, Hold or Toggle, the speech recognizer, the Action Button agent, auto-play or queue, background playback and reply notifications. |

No iPad screenshots are needed: the app target is iPhone only (`TARGETED_DEVICE_FAMILY = 1`).

## Open items before submitting

Things the user must decide or do. None of them has been done.

1. **Contact email.** Replace `<CONTACT EMAIL>` in `privacy-policy.md` and `support.md`, and `<PUBLISHER>` and `<DATE>` in the policy. Fill in the App Review contact name, phone and email (`review-notes.md`).
2. **Host the two pages.** Publish `privacy-policy.md` and `support.md` somewhere public (for example GitHub Pages or the project's website), delete the review-only sections at the end of the policy, and replace `<PRIVACY POLICY URL>` in `support.md`. Then enter both URLs in App Store Connect.
3. **Relay Runner download link.** Decide whether the review notes offer the reviewer Relay Runner for Mac; if so, replace `<RELAY RUNNER DOWNLOAD URL>` (the public release is `RelayRunner.dmg` in the latest release of `matthewthomas94/relay-runner-updates` on GitHub), otherwise delete that last paragraph.
4. **App Privacy.** Enter the answers in `app-privacy.md` on the website and agree with its two judgement calls.
5. **Age rating.** Enter the answers in `age-rating.md` and decide whether to keep 4+ or set a higher minimum.
6. **Demo video.** Record a new one on a real iPhone paired with a real Mac (`review-notes.md` explains why the existing one should not be attached).
7. **Build 4 or a new build.** Choose the build to attach to version 1.0. Check first:
   - **Version string.** The project sets `MARKETING_VERSION = 0.1` and `CURRENT_PROJECT_VERSION = 1` (`ios/RelayRemote.xcodeproj/project.pbxproj`). App Store Connect attaches only builds whose version matches the App Store version, 1.0. If build 4 was uploaded as 0.1, it cannot be used; a new build with `MARKETING_VERSION = 1.0` is needed.
   - **Privacy manifest.** The app has no `PrivacyInfo.xcprivacy`, but it uses APIs that need a declared reason: `UserDefaults`, free disk space (`PhononModel.swift`) and system uptime (`RemoteSession.swift`). If Apple's processing email for build 4 listed ITMS-91053 "Missing API declaration", a new build with a manifest is needed before review.
   - **Export compliance.** `ITSAppUsesNonExemptEncryption` is not in `Info.plist`, so App Store Connect asks about encryption for each build. The app uses SSH (swift-nio-ssh with Apple's CryptoKit), which is standard encryption; answer as for build 4 if it was already answered.
   - **What build 4 contains.** It must include the current features if the screenshots and description are to match it (the attach button, Phonon 2, the Action Button agent, background playback, the Workspace ticket view).
