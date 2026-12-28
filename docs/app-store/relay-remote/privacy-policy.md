# Relay Remote privacy policy

<!--
Ready to host as the App Store Privacy Policy URL. Before publishing:
- replace <CONTACT EMAIL> and <PUBLISHER> (the person or company named as the App Store seller);
- set the effective date;
- remove this comment and the "Code references" section at the end, which is for review only.
-->

Effective date: <DATE>

Relay Remote is an iPhone app that lets you talk to the agents in Relay Runner, a Mac app, on a Mac you own. This policy explains what the app does with your information. In short: Relay Remote has no account, no server of its own, no analytics, no advertising and no tracking. It connects only to your own Mac, and the publisher of the app receives none of your data.

## Who is responsible

Relay Remote is published by <PUBLISHER>. Contact: <CONTACT EMAIL>.

## What stays on your iPhone

- **Your voice.** When you hold to talk, the microphone audio is transcribed on the iPhone, either by the Phonon 2 model running on the device or by Apple's on-device speech recognizer. The audio is not recorded to a file and is never sent anywhere.
- **Notes you record.** When you tap Start Notetaker, the app records with the iPhone's microphone until you save or cancel, also while the phone is locked. The recording is kept in the app's own storage, left out of iCloud and device backups. Cancel deletes it. A saved one is deleted from the iPhone once your Mac has the whole recording.
- **Your chats.** The most recent 200 messages with each agent are kept in the app's own storage so the chat is there when you return.
- **Media from your agents.** Images, GIFs and videos your agents send are kept in the app's cache (up to 500 MB, oldest removed first). They are saved to Photos only when you choose Save to Photos, which uses add-only access.
- **Pairing details.** The app keeps the paired Mac's name, user name, addresses and identity fingerprint, and its own sign-in key. The key is created on the iPhone, held in the Secure Enclave where available and otherwise in the Keychain, and never leaves the device. Keychain items are not synced or backed up to other devices.
- **Your settings**, such as talk mode, playback choices and the speech recognizer.

Deleting the app removes all of this. Settings › Forget this Mac removes the pairing.

## What is sent to your Mac

Relay Remote talks only to the Mac you paired, over an encrypted SSH connection to the Mac's own Remote Login service, either on your local network or through Tailscale if you use it. Nothing passes through a server run by the publisher. The app sends:

- **When pairing:** a random device identifier created by the app, your iPhone's name, and the app's public key, so you can recognise and approve the device on the Mac. The Mac stores the public key in your `~/.ssh/authorized_keys` and the device name in Relay Runner's own storage until you unpair the device.
- **When you use it:** the text of your requests (spoken requests as their transcript, never as audio) and which agent they are for; photos and files you attach (photos are re-encoded as JPEG first); controls such as play, stop, replay and starting or stopping agents; changes you make to the agents' settings; and requests for the Workspace's ticket list or a ticket's text. Each connection also sends the device identifier, the iPhone's name and the app version.

What Relay Runner does with this on the Mac is covered by Relay Runner's own privacy documentation. In particular, your requests go to the Claude or Codex agent you chose, which runs under your own Anthropic or OpenAI account. Anthropic and OpenAI handle that data under their own terms and settings; Relay Remote and its publisher cannot see or change them. Files you attach are saved on the Mac in Relay Runner's folder so an agent can open them.

## Other network connections

- **Speech model download.** If you choose Phonon 2 (the default), the app downloads the model, about 360 MB, once from Hugging Face, where it is published. This is an ordinary file download: no information about you or your speech is sent, although, as with any download, Hugging Face's servers see your IP address. Choosing Apple's recognizer avoids this download.
- **Apple's speech assets.** Apple's on-device recognizer may download its language model from Apple the first time it is used.
- **Finding your Mac.** On your local network the app looks for your Mac with Bonjour. iOS asks for Local Network permission for this.
- **Links you tap,** for example in a ticket or the Get Tailscale link, open in Safari or the App Store, outside the app.

## Notifications

Reply notifications are created on the iPhone by the app itself while it is running in the background. There is no push notification service; nothing about your replies is sent to Apple or anyone else to deliver them.

## Permissions

| Permission | Used for |
| --- | --- |
| Microphone | Hearing your spoken requests, which are transcribed on the iPhone, and recording a note when you tap Start Notetaker. |
| Local Network | Finding and connecting to your Mac at home. |
| Camera | Scanning the pairing code shown on your Mac. Nothing is recorded. |
| Notifications | Reply notifications, if you turn them on. |
| Photos (add only) | Saving media from your agents when you choose Save to Photos. |

Photos you attach are chosen in the system photo picker, which gives the app only the photos you select.

## What the app does not do

Relay Remote contains no analytics, crash-reporting, advertising or tracking code, does not use your location, and does not share or sell information. The publisher does not receive, store or have access to your requests, files, chats or Mac.

## Children

Relay Remote is not directed to children. It controls software agents on a Mac that need a Claude or ChatGPT subscription, and those services set their own minimum ages.

## Your choices

You can unpair the iPhone on the Mac (Relay Runner › Settings › Relay Remote › Paired Devices), forget the Mac in the app, turn off any permission in iOS Settings, or delete the app to remove everything it stored. Because the publisher holds none of your data, there is nothing for the publisher to export or delete on your behalf; data on your Mac is under your control.

## Changes

If this policy changes, the new version will be posted at this address with a new effective date.

## Contact

Questions about this policy: <CONTACT EMAIL>.

---

## Code references (remove before publishing)

Each statement above, with the code that supports it, at the commit this file was added in.

| Statement | Code |
| --- | --- |
| Speech to an agent is transcribed on the device and sent as text | `ios/RelayRemote/Voice/SpeechRecognizer.swift` (`SpeechAnalyzer`/`SpeechTranscriber`, on device), `ios/RelayRemote/Voice/PhononUtterance.swift` (Phonon 2 on device), transcript sent through `RemoteSession.send(text:)` in `ios/RelayRemoteKit/Sources/RelayRemoteKit/RemoteSession.swift`; `NSMicrophoneUsageDescription` in `ios/RelayRemote/Info.plist` |
| A note is recorded only from Start Notetaker, kept out of backups, and deleted once the Mac has it | `ios/RelayRemote/Notes/NoteRecorder.swift`, `ios/RelayRemote/Notes/RecordingsModel.swift`, `ios/RelayRemoteKit/Sources/RelayRemoteKit/RecordingStore.swift` |
| 200 messages per agent kept locally | `ios/RelayRemote/Agents/ChatStore.swift` |
| Media cache, 500 MB | `ios/RelayRemoteKit/Sources/RelayRemoteKit/MediaInbox.swift` |
| Save to Photos, add-only | `ios/RelayRemote/Agents/MediaBubble.swift` (`PHPhotoLibrary.requestAuthorization(for: .addOnly)`); `NSPhotoLibraryAddUsageDescription` |
| Device key in Secure Enclave or Keychain, this device only | `ios/RelayRemoteKit/Sources/RelayRemoteKit/SecretStore.swift`, `ios/RelayRemoteKit/Sources/RelayRemoteKit/DeviceKey.swift` (`kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly` in `SecretStore.swift`) |
| Pairing sends a random device id, device name and public key | `ios/RelayRemote/AppModel.swift` (`UUID().uuidString`, `UIDevice.current.name`), `ios/RelayRemoteKit/Sources/RelayRemoteKit/PairingClient.swift` (`device_name`) |
| Mac stores the key and device name | `Sources/relay-runner/Remote/RelayRemoteAuthorizedKeys.swift`, `Sources/relay-runner/Remote/RelayRemotePairing.swift` (`RelayRemoteDeviceNames`), `Sources/relay-runner/Remote/RelayRemoteHost.swift` (`relay-remote-devices.json`) |
| Each connection sends device id, name and app version | `Hello` in `Sources/RelayRemoteProtocol/Frames.swift` |
| Requests, controls, settings, Workspace requests | `Utterance`, `Control`, `RemoteMode`, `SessionCommand` and related frames in `Sources/RelayRemoteProtocol/Frames.swift` |
| Attachments re-encoded as JPEG and uploaded; saved on the Mac | `ios/RelayRemote/Agents/AgentsScreen.swift` (`photosPicker`, `fileImporter`, `jpegData`), `FileUpload` in `Frames.swift`, `Sources/relay-remote-shell/main.swift` (`remote-uploads`, 50 MB limit) |
| SSH only to the paired Mac, host key pinned | `ios/RelayRemoteKit/Sources/RelayRemoteKit/HostKeyPinning.swift` (`validateHostKey`); see `ios/README.md`, Transport and Host key pinning |
| Phonon 2 download from Hugging Face | `ios/RelayRemote/Voice/PhononModel.swift` (`repository = "FluidInference/phonon-2-coreml"`, `AsrModels.download`); FluidAudio at the pinned revision `0b1f4628` resolves models from `https://huggingface.co` (`Sources/FluidAudio/ModelRegistry.swift`) |
| Bonjour discovery | `NSBonjourServices` (`_ssh._tcp`) and `NSLocalNetworkUsageDescription` in `ios/RelayRemote/Info.plist` |
| Camera only for the pairing code | `ios/RelayRemote/Onboarding/QRScannerView.swift`; `NSCameraUsageDescription` |
| Local notifications only | `ios/RelayRemote/Notifications/ReplyNotifier.swift`; no `aps-environment` entitlement in `ios/Config/RelayRemote.entitlements` |
| Links open outside the app | `ios/RelayRemote/MainApp/TicketModalView.swift` (`opensInTheBrowser`), `ios/RelayRemote/DesignSystem/RelayBanner.swift` (`tailscaleAppStoreURL`) |
| No analytics, crash reporting or ads | Dependencies are only swift-nio, swift-nio-ssh, swift-nio-transport-services (`ios/RelayRemoteKit/Package.swift`), FluidAudio (`ios/RelayRemote.xcodeproj/project.pbxproj`) and the repository's own `RelayRemoteProtocol`; logging is local `os_log` through `RemoteLogger` |

## Where `docs/privacy.md` disagrees with the code (remove before publishing)

`docs/privacy.md` describes the Mac app and was checked against the code for this policy. The code is the source of truth. These are the gaps; none of them is fixed here.

1. **Relay Remote is not mentioned at all.** The page has no section for the iPhone app, the SSH connection through Remote Login, or the paired phone as a place data goes.
2. **"Can leave the Mac" omits the phone.** Replies as text and as audio (`Speech`, `SpeechAudio`), status lines, Workspace tickets and ticket text, Mac settings and agent state, and media from `relay_remote_send_media` all go to the paired iPhone (`Sources/RelayRemoteProtocol/Frames.swift`; the app side in `Sources/relay-runner/Remote/`).
3. **Data arriving on the Mac from the phone is not listed.** Request text enters the voice pipeline as if spoken, and attached files are written to `~/Library/Application Support/relay-runner/remote-uploads/` (`Sources/relay-remote-shell/main.swift`).
4. **Storage changes are not listed.** Pairing writes a restricted line per device to `~/.ssh/authorized_keys` (`RelayRemoteAuthorizedKeys.swift`) and device names to `relay-remote-devices.json` (`RelayRemoteHost.swift`); `relay-remote-tailscale-devices.json` records which devices got a Tailscale address. The page says the app root holds "the project registry, local databases, voice runtime, caches, and recovery metadata", which does not cover these, and `~/.ssh` is outside the app root.
5. **"Raw microphone audio … passed to local Parakeet"** is true on the Mac but not in Remote mode, where the Mac microphone is muted and the phone transcribes with Phonon 2 or Apple's recognizer (`ios/RelayRemote/Voice/`).
6. **Downloads are incomplete.** The page lists provider tools, Kokoro, Parakeet and Sparkle. It omits the Tailscale installer the Mac can download from `pkgs.tailscale.com` (Settings › Relay Remote, see `ios/README.md`, Tailscale) and, on the phone, the Phonon 2 model from Hugging Face.
7. **Sleep.** While a phone has Remote mode on, the Mac holds a power assertion against idle sleep (`docs/relay-remote.md`, step 8). Not a data flow, but the page's permission and storage sections would be the place a reader looks for it.
