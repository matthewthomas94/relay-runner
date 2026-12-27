# Relay Remote: App Privacy answers

For App Store Connect › Relay Remote › App Privacy. The user enters these on the website; nothing has been submitted.

## Recommended answer

**"Do you or your third-party partners collect data from this app?" → No, we do not collect data from this app.**

The App Store page will then show **Data Not Collected**. Tracking: **No** (there is nothing to track with; the app never calls App Tracking Transparency and has no advertising or analytics code).

### Why "not collected" is accurate

Apple defines *collect* as "transmitting data off the device in a way that allows you and/or your third-party partners to access it for a period longer than what is necessary to service the transmitted request in real time" ([App Privacy Details](https://developer.apple.com/app-store/app-privacy-details/)).

Relay Remote sends data off the iPhone to exactly one place: the user's own Mac, over SSH to the Mac's Remote Login, directly or through the user's own Tailscale network. The publisher runs no server, receives nothing and cannot access the Mac. There are no third-party partners in the app: its only dependencies are Apple's swift-nio packages, swift-nio-ssh, FluidAudio (on-device speech) and the repository's own protocol code. So neither the developer nor a partner can access the data, which is the test Apple applies.

### Judgement calls the user should agree with

1. **Agents' model providers.** On the Mac, Relay Runner passes request text to the Claude or Codex CLI, which sends it to Anthropic or OpenAI under the user's own subscription. That happens in the Mac app, under the user's own account with those companies; they are not the developer's partners for this app, and the developer has no access. This is the main reason to describe the flow in the privacy policy (it is) rather than declare it here. If the user prefers the more cautious reading, declare **User Content › Other User Content** as collected, *not linked* to identity, *not* used for tracking, purpose **App Functionality**.
2. **Model download.** Phonon 2 is downloaded once from Hugging Face. The request carries no user data; Hugging Face sees only the IP address, as for any download, and is not used for analytics or advertising. Apple does not ask for IP addresses that are only used to deliver content.

## Data the app handles, type by type

Using App Store Connect's data types. "Collected" is the answer to enter; every row is **No**.

| Apple data type | What the app does | Leaves the iPhone? | Collected | Code |
| --- | --- | --- | --- | --- |
| Contact Info (name, email, phone, address) | Nothing. No account or sign-up. | No | No | No account code anywhere in `ios/RelayRemote/` |
| Health & Fitness | Nothing. | No | No | — |
| Financial Info, Purchases | Nothing. No in-app purchases. | No | No | No StoreKit use |
| Location (precise, coarse) | Nothing. Bonjour finds the Mac on the local network; no location API is used. | No | No | `NSBonjourServices` in `ios/RelayRemote/Info.plist`; no CoreLocation import |
| Sensitive Info | Nothing. | No | No | — |
| Contacts | Nothing. | No | No | No Contacts framework |
| User Content › Audio Data | What the user says to an agent is transcribed on the iPhone and discarded. A note the user records with Start Notetaker is kept on the phone until the user's own Mac has it. | A saved note recording, to the user's Mac only | No | `ios/RelayRemote/Voice/SpeechRecognizer.swift`, `ios/RelayRemote/Voice/PhononUtterance.swift`, `ios/RelayRemote/Notes/NoteRecorder.swift`, `ios/RelayRemoteKit/Sources/RelayRemoteKit/RecordingStore.swift` |
| User Content › Photos or Videos | Photos the user picks are sent to the user's own Mac. Media from agents is cached on the phone. | To the user's Mac only | No | `ios/RelayRemote/Agents/AgentsScreen.swift` (`photosPicker`, `fileImporter`), `ios/RelayRemoteKit/Sources/RelayRemoteKit/MediaInbox.swift` |
| User Content › Emails or Text Messages | Nothing. | No | No | — |
| User Content › Other User Content | Request text and attached files are sent to the user's own Mac; chats are kept on the phone. | To the user's Mac only | No (see judgement call 1) | `Utterance`, `FileUpload` in `Sources/RelayRemoteProtocol/Frames.swift`; `ios/RelayRemote/Agents/ChatStore.swift` |
| Browsing History, Search History | Nothing. Links open in Safari. | No | No | `opensInTheBrowser` in `ios/RelayRemote/MainApp/TicketModalView.swift` |
| Identifiers › User ID | None. | No | No | — |
| Identifiers › Device ID | A random identifier made at pairing, plus the iPhone's name, are sent to the user's own Mac so the user can recognise and unpair the device. Not the IDFA or IDFV. | To the user's Mac only | No | `UUID().uuidString` and `UIDevice.current.name` in `ios/RelayRemote/AppModel.swift`; `Hello` in `Frames.swift` |
| Usage Data (product interaction, advertising data) | None recorded or sent. | No | No | No analytics dependency (`ios/RelayRemoteKit/Package.swift`, `ios/RelayRemote.xcodeproj/project.pbxproj`) |
| Diagnostics (crash data, performance data) | Logs go to the device's own unified log through `RemoteLogger`; no crash reporter. | No | No | `ios/RelayRemoteKit/Sources/RelayRemoteKit/RemoteLogger.swift` |
| Other Data | Nothing else. | No | No | — |

Apple's own TestFlight and App Store crash reports, shared by users who opt in, are Apple's, not the app's, and are not declared.

## If the cautious reading is chosen

Answer **Yes, we collect data**, then declare only:

- **User Content › Other User Content**: collected; linked to the user: **No**; used for tracking: **No**; purpose: **App Functionality**.

Leave everything else undeclared. The privacy policy already describes this flow either way.
