# Relay Remote support

<!--
Ready to host as the App Store Support URL. Before publishing, replace
<CONTACT EMAIL> and remove this comment.
-->

Relay Remote is the iPhone companion to Relay Runner on the Mac. It lets you talk to Relay Runner's agents, hear their replies, read your Workspace tickets and change the agents' settings from your iPhone.

**Contact:** <CONTACT EMAIL>. Please include your iPhone model, iOS version, the Relay Remote version (iOS Settings › Apps › Relay Remote) and what you saw on screen. Don't send pairing codes, keys or fingerprints: nobody needs them to help you.

## What you need

- A Mac running Relay Runner, awake and with you logged in.
- Remote Login turned on: System Settings › General › Sharing › Remote Login. Relay Remote connects to the Mac's built-in SSH server and needs nothing else installed.
- The agents on the Mac signed in with your own Claude or ChatGPT subscription.
- An iPhone with iOS 26 or later, on the same network as the Mac. To use it away from home, install Tailscale on both and sign them in to the same tailnet.

## Set up

1. On the Mac, open Relay Runner › Settings › Relay Remote and choose Pair a Device. A one-time code appears; it expires after ten minutes.
2. On the iPhone, open Relay Remote, allow the permissions you want, and scan the code (or copy it on the Mac and use Paste code).
3. Check that the name and fingerprint on the iPhone match the Mac, then choose Allow on the Mac.

Relay Remote signs in with a key, never a password. For extra safety, turn off password sign-in for SSH on the Mac, as the [Relay Remote user guide](https://github.com/matthewthomas94/relay-runner/blob/main/docs/relay-remote.md#2-turn-off-password-sign-in) describes.

## Using it

- **Talk:** hold the Talk button, speak, and release to send. In Settings you can switch to Toggle: tap once to start and again to send. Typed messages work too.
- **Agents:** each agent has its own tab. A message to an agent that isn't running starts it.
- **Remote mode** (Settings › Voice): on, the phone listens and speaks and the Mac stays quiet; off, the Mac does as usual and the phone shows replies as text.
- **Replies:** Auto-play reads each reply as it arrives; Queue waits for you to press Play.
- **Workspace:** tickets from your Mac's board, by project. Tap one to read it.
- **Action button, Control Center and Shortcuts:** add the Talk control or the "Talk to Relay" shortcut. Choose which agent it talks to in Settings › Voice › Action Button Agent.
- **Speech recognition:** Phonon 2 (English only, a one-time download of about 360 MB) or Apple's recognizer, which follows your device language.

## Troubleshooting

| What you see | What to do |
| --- | --- |
| **Mac unreachable** | The Mac is asleep, off, or not on your network. Wake it and check Remote Login is on. Away from home, check Tailscale is connected on the iPhone (the banner offers Get Tailscale if it is missing). If you added Tailscale after pairing, pair again so the phone learns the Mac's Tailscale address. |
| **Relay Runner isn’t running** | The Mac answered but Relay Runner isn't open. Open it on the Mac. |
| **"George isn’t running"** (or another agent) | Tap Start, or send it a message, which starts it. |
| **"The Mac no longer accepts this iPhone's key"** | The iPhone was unpaired on the Mac, or its key was removed there. Forget this Mac in Settings and pair again. |
| **"The Mac's SSH host key does not match"** | The Mac's identity no longer matches the one from pairing, and the app refused to connect. If you reinstalled or restored macOS, unpair the phone on the Mac, Forget this Mac on the phone, and pair again. If nothing changed on the Mac, don't continue: try again from your home network. |
| **Pair a Device is greyed out on the Mac** | Remote Login is off. Turn it on, then choose Check Again. |
| **No reply notifications** | They need Settings › Voice › Reply notifications on, notifications allowed in iOS Settings, and the app still running in the background. Nothing arrives after the app is closed from the app switcher or the phone restarts. |
| **Phonon 2 failed to download** | Check you are online, not in Low Data Mode and have about 400 MB free, then tap Retry. Talking still works with Apple's recognizer meanwhile. |

The full guide, including Tailscale setup and why port forwarding is discouraged, is the [Relay Remote user guide](https://github.com/matthewthomas94/relay-runner/blob/main/docs/relay-remote.md).

## Unpair or remove

- On the Mac: Relay Runner › Settings › Relay Remote › Paired Devices › Unpair. The iPhone can no longer sign in.
- On the iPhone: Settings › Forget this Mac, or delete the app to remove everything it stored.

## Privacy

Relay Remote has no account and no server; it connects only to your Mac. See the [privacy policy](<PRIVACY POLICY URL>).
