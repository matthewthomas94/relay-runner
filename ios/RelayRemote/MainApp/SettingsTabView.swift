import Network
import RelayRemoteKit
import RelayRemoteProtocol
import SwiftUI
import UserNotifications

/// Settings (27): Voice, Orchestrator, Mac and Pairing, no page title.
/// Voice's phone-only rows work whatever the Mac is doing; speech speed and
/// the Orchestrator rows are the Mac's and disable when it is unreachable.
struct SettingsTabView: View {
    let model: AppModel

    var body: some View {
        if let session = model.session, let mac = model.paired {
            SettingsContent(model: model, session: session, mac: mac)
        } else {
            #if DEBUG
            if LaunchOptions.current.sampleSettings, let sample = SettingsSample.make() {
                SettingsContent(model: model, session: sample.session, mac: sample.mac, preview: sample.state)
            } else {
                TabPlaceholder(title: "Settings", detail: "Pair with your Mac to change its settings.")
            }
            #else
            TabPlaceholder(title: "Settings", detail: "Pair with your Mac to change its settings.")
            #endif
        }
    }
}

#if DEBUG
/// A never-connecting session and a made-up Mac, for the sample screenshot.
private enum SettingsSample {
    private struct NoTransport: RemoteTransport {
        func connect(to endpoint: NWEndpoint, credentials: SSHCredentials) async throws -> RemoteConnection {
            throw CancellationError()
        }
    }

    @MainActor static func make() -> (session: RemoteSession, mac: PairedMac, state: SettingsState)? {
        guard let key = try? DeviceKeyStore.loadOrCreate(in: InMemorySecretStore(), secureEnclaveAvailable: false)
        else { return nil }
        let mac = PairedMac(deviceID: "sample", deviceName: "Studio Mac", user: "me", hosts: [], port: 22,
                            hostKeyFingerprints: ["SHA256:Q2v8aBcDeFgHiJkLmNoPqRsTuVwXyZ0123456789k1Rm"])
        let session = RemoteSession(
            configuration: SessionConfiguration(deviceID: "sample", deviceName: "iPhone", appVersion: "0",
                                                credentials: SSHCredentials(user: "me", privateKey: key.privateKey,
                                                                            pinnedHostKeys: []),
                                                resumeAfterSeq: nil, remoteMode: true),
            transport: NoTransport(), endpoints: StaticEndpoints([]))
        let state = SettingsState(
            speechSpeedPercent: 100, provider: "claude", model: "opus", effort: "medium", sizing: "orchestrator",
            modelOptions: [SettingOption(value: "opus", label: "Opus"), SettingOption(value: "sonnet", label: "Sonnet"),
                           SettingOption(value: "haiku", label: "Haiku")],
            effortOptions: [SettingOption(value: "low", label: "Low"), SettingOption(value: "medium", label: "Medium"),
                            SettingOption(value: "high", label: "High"), SettingOption(value: "xhigh", label: "Extra high")],
            sizingOptions: [SettingOption(value: "orchestrator", label: "Orchestrator decides")])
        return (session, mac, state)
    }
}
#endif

private struct SettingsContent: View {
    let model: AppModel
    let session: RemoteSession
    let mac: PairedMac

    @State private var settings: SettingsViewModel
    @State private var talk = TalkModePreference().mode
    @State private var speechEngine = SpeechEnginePreference().engine
    @State private var triggerAgent = TriggerAgentPreference().agent
    @State private var notificationsOn = ReplyNotificationsPreference().isOn
    @State private var notificationsDenied = false
    @State private var confirmingStop = false
    @State private var confirmingForget = false

    init(model: AppModel, session: RemoteSession, mac: PairedMac, preview: SettingsState? = nil) {
        self.model = model
        self.session = session
        self.mac = mac
        _settings = State(initialValue: SettingsViewModel(session: session, previewState: preview))
    }

    private var status: MacSessionStatus { MacSessionStatus(session) }

    var body: some View {
        ScrollView {
            // Every section in one glass panel, like the desktop Settings
            // detail panel (RR-552, Figma 27).
            VStack(alignment: .leading, spacing: 24) {
                voice
                RingSection(ring: model.ring)
                orchestrator
                macSection
                pairing
            }
            .padding(.top, 18)
            .padding(.bottom, 22)
            .padding(.horizontal, 16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .relayGlass(.panel)
            .padding(.horizontal, RelayMetrics.screenMargin)
            .padding(.top, 16)
            .padding(.bottom, 24)
            .padding(.bottom, AgentChatFeed.bottomFade)
        }
        .scrollIndicators(.hidden)
        // No mask over the scroll view (RR-601): masking pushed the whole
        // scrolling glass panel through an offscreen pass every frame. The top
        // edge fades under `StatusBarScrim`; the bottom scrolls straight under
        // the tab bar's glass (user, 2026-11-27).
        .defaultScrollAnchor(LaunchOptions.current.scrollsToBottom ? .bottom : .top)
        .task {
            settings.start()
            await refreshNotificationPermission()
        }
        .confirmationDialog("Stop all agents?", isPresented: $confirmingStop, titleVisibility: .visible) {
            Button("Stop all", role: .destructive) { session.send(sessionCommand: .stop) }
        } message: {
            Text("Every running agent on your Mac stops.")
        }
        .confirmationDialog("Forget this Mac?", isPresented: $confirmingForget, titleVisibility: .visible) {
            Button("Forget this Mac", role: .destructive) { model.forget() }
        } message: {
            Text("You will pair this iPhone again to use it.")
        }
    }

    // MARK: Voice

    private var voice: some View {
        SettingsSection("Voice") {
            SettingsRow {
                ToggleRow(title: "Remote mode",
                          subtitle: model.remoteMode ? "Voice runs on this iPhone." : "Voice runs on your Mac.",
                          isOn: Bindable(model).remoteMode)
            }
            SettingsRow {
                SegmentedRow(title: "Talk", options: [("Hold", TalkMode.hold), ("Toggle", TalkMode.toggle)],
                             selection: $talk)
            }
            SettingsRow { speechRecognition }
            SettingsRow {
                // RR-557: who "Talk to Relay" talks to.
                SegmentedRow(title: "Action Button Agent",
                             subtitle: "The agent the Action button and the Talk control talk to.",
                             options: AgentsModel.slugs.map { (AgentsModel.name($0), $0) },
                             selection: $triggerAgent)
            }
            SettingsRow {
                // Off queues replies until you press Play.
                ToggleRow(title: "Auto-play replies",
                          subtitle: "Speaks replies as they arrive. Off, they wait for Play.",
                          isOn: Binding(get: { model.playbackMode == .autoPlay },
                                        set: { model.playbackMode = $0 ? .autoPlay : .onDemand }))
            }
            SettingsRow {
                // RR-568: on turns Auto-play on; turning Auto-play off turns it off.
                ToggleRow(title: "Background playback",
                          subtitle: "Speaks replies when you're in another app or the phone is locked.",
                          isOn: Bindable(model).backgroundPlayback)
            }
            SettingsRow {
                ToggleRow(title: "Reply notifications",
                          subtitle: notificationsDenied
                              ? "Notifications are off for Relay Runner. Turn them on in iOS Settings."
                              : "While the app runs in the background.",
                          isOn: Binding(get: { notificationsOn && !notificationsDenied },
                                        set: { setNotifications($0) }))
            }
            SettingsRow(isLast: true) { speechSpeed }
        }
        .onChange(of: talk) { _, mode in TalkModePreference().mode = mode }
        .onChange(of: speechEngine) { _, engine in model.setSpeechEngine(engine) }
        .onChange(of: triggerAgent) { _, agent in TriggerAgentPreference().agent = agent }
    }

    /// RR-558: Phonon 2 (recommended, the default) or Apple's on-device
    /// recognizer, and while Phonon is chosen, how far it has got.
    private var speechRecognition: some View {
        VStack(alignment: .leading, spacing: 8) {
            SegmentedRow(title: "Speech Recognition",
                         subtitle: "Phonon 2 is more accurate but uses more memory and battery. Apple is lighter and quicker, but less accurate.",
                         options: [("Phonon 2", SpeechEngine.phonon), ("Apple", SpeechEngine.apple)],
                         selection: $speechEngine)
            if speechEngine == .phonon {
                HStack(alignment: .center, spacing: 8) {
                    Text(model.phonon.status.settingsLine)
                        .relayTextStyle(.caption).foregroundStyle(RelayColor.neutral7)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if case .failed = model.phonon.status {
                        Button { model.phonon.retry() } label: { RelayButtonLabel("Retry", icon: .rotateCcw) }
                            .buttonStyle(.relaySecondary)
                    }
                }
            }
        }
    }

    private var speechSpeed: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Speech speed").relayTextStyle(.body).foregroundStyle(RelayColor.neutral10)
            // While the Mac's settings load, a skeleton of the slider (user, 2026-11-28).
            ZStack {
                if settings.phase == .loading {
                    SkeletonField(label: "Loading speech speed") {
                        Color.clear.frame(maxWidth: .infinity).frame(height: RelayMetrics.controlHeight)
                            .skeletonOutline(radius: 12)
                            .overlay(alignment: .leading) { SkeletonLine(width: 90, height: 10).padding(.leading, 14) }
                    }
                    .transition(.relaySkeleton)
                } else {
                    SpeedSlider(value: Binding(get: { settings.speechSpeed }, set: { settings.dragSpeed(to: $0) }),
                                range: SettingsViewModel.speedRange,
                                onCommit: { settings.commitSpeed($0) })
                    .disabled(!settings.isEnabled)
                    .opacity(settings.isEnabled ? 1 : 0.4)
                    .transition(.relayAfterSkeleton)
                }
            }
            .animation(RelayMotion.enter, value: settings.phase == .loading)
            if let line = macBackedLine {
                Text(line).relayTextStyle(.caption).foregroundStyle(RelayColor.neutral7)
            }
        }
    }

    /// The one line under the Mac-backed controls: why they are off, or why a
    /// change was refused.
    private var macBackedLine: String? {
        if case .unavailable(let line) = settings.phase { return line }
        return settings.errorLine
    }

    private func setNotifications(_ on: Bool) {
        guard on else {
            notificationsOn = false
            ReplyNotificationsPreference().isOn = false
            return
        }
        Task {
            let center = UNUserNotificationCenter.current()
            var status = await center.notificationSettings().authorizationStatus
            if status == .notDetermined {
                _ = try? await center.requestAuthorization(options: [.alert, .sound])
                status = await center.notificationSettings().authorizationStatus
            }
            let allowed = status == .authorized || status == .provisional || status == .ephemeral
            notificationsDenied = !allowed
            notificationsOn = allowed
            ReplyNotificationsPreference().isOn = allowed
        }
    }

    private func refreshNotificationPermission() async {
        let status = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
        notificationsDenied = status == .denied
    }

    // MARK: Orchestrator

    private var orchestrator: some View {
        SettingsSection("Orchestrator") {
            SettingsRow {
                ChoiceRow(title: "Model", options: settings.modelOptions, value: settings.model,
                          label: settings.label(for: settings.model, in: settings.modelOptions),
                          isEnabled: settings.isEnabled, loading: settings.phase == .loading,
                          choose: settings.choose(model:))
            }
            SettingsRow {
                ChoiceRow(title: "Effort", options: settings.effortOptions, value: settings.effort,
                          label: settings.label(for: settings.effort, in: settings.effortOptions),
                          isEnabled: settings.isEnabled, loading: settings.phase == .loading,
                          choose: settings.choose(effort:))
            }
            SettingsRow(isLast: true) {
                ChoiceRow(title: "Sub-agent sizing", options: settings.sizingOptions, value: settings.sizing,
                          label: settings.label(for: settings.sizing, in: settings.sizingOptions),
                          isEnabled: settings.isEnabled, loading: settings.phase == .loading,
                          choose: settings.choose(sizing:))
            }
        }
    }

    // MARK: Mac

    private var macSection: some View {
        SettingsSection("Mac") {
            SettingsRow {
                VStack(alignment: .leading, spacing: 0) {
                    Text(mac.deviceName).relayTextStyle(.body).foregroundStyle(RelayColor.neutral10)
                    Text(connectionLine).relayTextStyle(.caption).foregroundStyle(RelayColor.neutral7)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            SettingsRow(isLast: true) {
                HStack {
                    VStack(alignment: .leading, spacing: 0) {
                        Text("Running agents").relayTextStyle(.body).foregroundStyle(RelayColor.neutral10)
                        Text(runningAgentsLine).relayTextStyle(.caption).foregroundStyle(RelayColor.neutral7)
                    }
                    Spacer(minLength: 8)
                    Button { confirmingStop = true } label: { RelayButtonLabel("Stop all", icon: .power) }
                        .buttonStyle(.relayDanger)
                        .disabled(runningAgents.isEmpty || !reachable)
                }
            }
        }
    }

    private var reachable: Bool { session.state == .connected || session.state == .connectedToApp }

    private var runningAgents: [String] {
        status.agents.isEmpty ? status.runningAgents : status.agents.filter(\.running).map(\.agent)
    }

    private var runningAgentsLine: String {
        let names = runningAgents.map { $0.prefix(1).uppercased() + $0.dropFirst() }
        switch names.count {
        case 0: return reachable ? "None" : "Unknown"
        case 1: return names[0]
        default: return names.dropLast().joined(separator: ", ") + " and " + names[names.count - 1]
        }
    }

    private var connectionLine: String {
        switch status.phase {
        case .connecting: return "Connecting…"
        case .unreachable: return "Not reachable"
        case .appNotRunning: return "Relay Runner isn't running"
        default: return "Connected"
        }
    }

    // MARK: Pairing

    private var pairing: some View {
        VStack(alignment: .leading, spacing: 8) {
            SettingsSection("Pairing") {
                SettingsRow {
                    VStack(alignment: .leading, spacing: 0) {
                        Text("Mac key").relayTextStyle(.body).foregroundStyle(RelayColor.neutral10)
                        Text(fingerprintLine).relayTextStyle(.caption).foregroundStyle(RelayColor.neutral7)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                SettingsRow(isLast: true) {
                    Button { confirmingForget = true } label: {
                        Text("Forget this Mac").relayTextStyle(.body).foregroundStyle(RelayColor.error)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .buttonStyle(.relayPlain)
                }
            }
            Text("Also unpair it on your Mac.")
                .relayTextStyle(.caption).foregroundStyle(RelayColor.neutral7)
        }
    }

    /// `SHA256:` and the first and last characters of the Mac's key.
    private var fingerprintLine: String {
        guard let fingerprint = mac.hostKeyFingerprints.first else { return "Unknown" }
        guard fingerprint.count > 16 else { return fingerprint }
        return fingerprint.prefix(12) + "…" + fingerprint.suffix(4)
    }
}

// MARK: - Relay Ring (RR-616)

/// "Pair a ring" until a ring is paired, then the ring's connection, battery
/// and charging with Forget ring. Bluetooth is asked for only on the first tap.
private struct RingSection: View {
    let ring: RingController
    @Environment(\.openURL) private var openURL

    var body: some View {
        SettingsSection("Relay Ring") {
            SettingsRow(isLast: true) {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 0) {
                        Text(title).relayTextStyle(.body).foregroundStyle(RelayColor.neutral10)
                        Text(ring.settingsLine).relayTextStyle(.caption)
                            .foregroundStyle(isFailure ? RelayColor.error : RelayColor.neutral7)
                            .fixedSize(horizontal: false, vertical: true)
                            .contentTransition(.opacity)
                            .animation(RelayMotion.enter, value: ring.settingsLine)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    action
                }
            }
        }
    }

    private var title: String {
        switch ring.phase {
        case .unpaired, .searching, .failed(.notFound), .failed(.notPaired): return "Pair a ring"
        default: return "Relay Ring"
        }
    }

    private var isFailure: Bool {
        if case .failed = ring.phase { return true }
        return false
    }

    @ViewBuilder private var action: some View {
        switch ring.phase {
        case .unpaired, .failed(.notFound), .failed(.notPaired):
            Button { ring.pair() } label: { RelayButtonLabel(isFailure ? "Try again" : "Pair") }
                .buttonStyle(.relaySecondary)
        case .searching:
            Button { ring.cancelPairing() } label: { RelayButtonLabel("Cancel") }
                .buttonStyle(.relaySecondary)
        case .failed(.staleBond):
            Button { ring.pair() } label: { RelayButtonLabel("Pair again") }
                .buttonStyle(.relaySecondary)
        case .bluetoothDenied:
            Button {
                if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
            } label: { RelayButtonLabel("Settings") }
                .buttonStyle(.relaySecondary)
        case .connecting, .connected, .waiting, .bluetoothOff, .failed(.unsupported):
            if ring.isPaired {
                Button { ring.forget() } label: { RelayButtonLabel("Forget ring") }
                    .buttonStyle(.relayDanger)
            } else if ring.phase == .connecting || ring.phase == .bluetoothOff {
                Button { ring.cancelPairing() } label: { RelayButtonLabel("Cancel") }
                    .buttonStyle(.relaySecondary)
            }
        }
    }
}

// MARK: - Pieces

/// A heading and its rows, inside the one Settings panel.
private struct SettingsSection<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content

    init(_ title: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).relayTextStyle(.cardTitle).foregroundStyle(RelayColor.neutral10)
            VStack(spacing: 0) { content }
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// A row in a section's panel, with a hairline under it unless it is the last.
private struct SettingsRow<Content: View>: View {
    var isLast = false
    @ViewBuilder let content: Content

    var body: some View {
        content
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .overlay(alignment: .bottom) {
                if !isLast { Rectangle().fill(Color.white.opacity(0.08)).frame(height: 1) }
            }
    }
}

private struct ToggleRow: View {
    let title: String
    let subtitle: String
    @Binding var isOn: Bool

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 0) {
                Text(title).relayTextStyle(.body).foregroundStyle(RelayColor.neutral10)
                Text(subtitle).relayTextStyle(.caption).foregroundStyle(RelayColor.neutral7)
            }
            Spacer(minLength: 8)
            Toggle(title, isOn: $isOn).labelsHidden().toggleStyle(RelayToggleStyle())
        }
    }
}

/// The styles board's switch: a white track with a black knob when on.
private struct RelayToggleStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Button { configuration.isOn.toggle() } label: {
            Capsule()
                .fill(configuration.isOn ? RelayColor.neutral10 : RelayColor.neutral5)
                .frame(width: 52, height: 32)
                .overlay(alignment: configuration.isOn ? .trailing : .leading) {
                    Circle().fill(configuration.isOn ? RelayColor.neutral1 : RelayColor.neutral10)
                        .frame(width: 24, height: 24).padding(4)
                }
                .animation(RelayMotion.move, value: configuration.isOn)
        }
        .buttonStyle(.relayPlain)
        .accessibilityRepresentation { Toggle(isOn: configuration.$isOn) { configuration.label } }
    }
}

private struct SegmentedRow<Value: Hashable>: View {
    let title: String
    var subtitle: String?
    let options: [(String, Value)]
    @Binding var selection: Value
    @Namespace private var pill

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 0) {
                Text(title).relayTextStyle(.body).foregroundStyle(RelayColor.neutral10)
                if let subtitle { Text(subtitle).relayTextStyle(.caption).foregroundStyle(RelayColor.neutral7) }
            }
            HStack(spacing: 0) {
                ForEach(options.indices, id: \.self) { index in
                    let option = options[index]
                    let selected = option.1 == selection
                    Button { withAnimation(RelayMotion.move) { selection = option.1 } } label: {
                        Text(option.0).relayTextStyle(.control)
                            .foregroundStyle(selected ? RelayColor.neutral10 : RelayColor.neutral7)
                            .animation(RelayMotion.enter, value: selected)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .background {
                                // One pill that slides to the selected option:
                                // the Mac's SettingsSegmentedPicker, black at
                                // 72% with the kit's small shadow.
                                if selected {
                                    RoundedRectangle(cornerRadius: RelayMetrics.buttonRadius, style: .continuous)
                                        .fill(RelayColor.neutral1.opacity(0.72))
                                        .shadow(color: .black.opacity(Double(0x16) / 255), radius: 0.75, y: 0.5)
                                        .shadow(color: .black.opacity(Double(0x20) / 255), radius: 3, y: 2)
                                        .matchedGeometryEffect(id: "pill", in: pill)
                                }
                            }
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.relayPlain)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
            // The Mac's toggle buttons: a neutral-3 track, radius 16, 4 pt in
            // (Figma Final 27, user 2026-11-27).
            .padding(4)
            .frame(height: RelayMetrics.controlHeight)
            .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(RelayColor.neutral3.opacity(0.5)))
        }
    }
}

/// A row whose value is a pill that opens the choices the Mac sent.
private struct ChoiceRow: View {
    let title: String
    let options: [SettingOption]
    let value: String?
    let label: String
    let isEnabled: Bool
    /// While the Mac's settings load, a skeleton of the menu.
    var loading = false
    let choose: (String) -> Void

    var body: some View {
        HStack(spacing: 8) {
            Text(title).relayTextStyle(.body).foregroundStyle(RelayColor.neutral10)
                .lineLimit(1).minimumScaleFactor(0.8).layoutPriority(-1)
            Spacer(minLength: 8)
            ZStack(alignment: .trailing) {
                if loading {
                    SkeletonField(label: "Loading \(title)") {
                        Color.clear.frame(width: 120, height: RelayMetrics.controlHeight)
                            .skeletonOutline(radius: 12)
                            .overlay(alignment: .leading) { SkeletonLine(width: 64, height: 10).padding(.leading, 12) }
                    }
                    .transition(.relaySkeleton)
                } else {
                    menu.transition(.relayAfterSkeleton)
                }
            }
            .animation(RelayMotion.enter, value: loading)
        }
    }

    private var menu: some View {
        RelayDropdown(title: title, label: label, options: options.map { ($0.value, $0.label) }, selection: value,
                      choose: choose)
            .disabled(!isEnabled || options.isEmpty)
            .opacity(isEnabled ? 1 : 0.4)
    }
}

/// The Figma's fields (select, segmented control, text box): black at 50%
/// with a hairline of #212529 at 50%, radius 12.
struct FieldSurface: ViewModifier {
    var stroke: Color = RelayColor.neutral4.opacity(0.5)

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: RelayMetrics.buttonRadius, style: .continuous)
        content.background(shape.fill(RelayColor.neutral1.opacity(0.5))
            .overlay(shape.strokeBorder(stroke, lineWidth: 1)))
    }
}

/// The Mac's `SettingsSlider` look (Figma 27): a rounded track, a white fill up
/// to a thin upright thumb, and the value printed inside the track. Reports the
/// final value on release.
private struct SpeedSlider: View {
    @Binding var value: Double
    let range: ClosedRange<Double>
    let onCommit: (Double) -> Void
    @Environment(\.isEnabled) private var isEnabled

    /// Keeps the thumb clear of the rounded ends, as on the Mac.
    private static let thumbInset: CGFloat = 8

    var body: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            let height = proxy.size.height
            let fraction = min(max((value - range.lowerBound) / (range.upperBound - range.lowerBound), 0), 1)
            let thumb = Self.thumbInset + (width - Self.thumbInset * 2) * fraction
            let shape = RoundedRectangle(cornerRadius: RelayMetrics.buttonRadius, style: .continuous)
            ZStack {
                shape.fill(RelayGlass.control.tint)
                shape.fill(RelayColor.neutral10.opacity(isEnabled ? 0.72 : 0.3))
                    .mask(alignment: .leading) { Rectangle().frame(width: fraction >= 1 ? width : thumb) }
                Capsule()
                    .fill(RelayColor.neutral10)
                    .shadow(color: .black.opacity(0.35), radius: 3, y: 1)
                    .frame(width: 2.5, height: height - 14)
                    .position(x: thumb, y: height / 2)
                // The value sits on the wider side of the thumb: dark on the fill, grey beside it.
                Text(String(format: "%.1fx", value))
                    .relayTextStyle(.caption)
                    .monospacedDigit()
                    .foregroundStyle(fraction >= 0.5 ? RelayColor.neutral1 : RelayColor.neutral7)
                    .fixedSize()
                    .position(x: fraction >= 0.5 ? thumb / 2 : (thumb + width) / 2, y: height / 2)
            }
            .contentShape(shape)
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { drag in value = position(drag.location.x, width: width) }
                .onEnded { drag in onCommit(position(drag.location.x, width: width)) })
        }
        .frame(height: RelayMetrics.controlHeight)
        // A selection tick at each 0.1x step while dragging.
        .sensoryFeedback(.selection, trigger: (value * 10).rounded())
        .accessibilityElement()
        .accessibilityLabel("Speech speed")
        .accessibilityValue(String(format: "%.1fx", value))
        .accessibilityAdjustableAction { direction in
            let step = direction == .increment ? 0.1 : -0.1
            let next = min(max(value + step, range.lowerBound), range.upperBound)
            value = next
            onCommit(next)
        }
    }

    private func position(_ x: CGFloat, width: CGFloat) -> Double {
        let fraction = min(max((x - Self.thumbInset) / max(width - Self.thumbInset * 2, 1), 0), 1)
        return range.lowerBound + Double(fraction) * (range.upperBound - range.lowerBound)
    }
}
