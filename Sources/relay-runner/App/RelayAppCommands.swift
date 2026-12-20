import Foundation
import RelayRemoteProtocol

struct RelayAppCommandError: Error, Equatable {
    let message: String
    init(_ message: String) { self.message = message }
}

/// A surface `navigate` can show (RR-459).
enum RelayAppDestination: Equatable {
    case workspace
    case notetaker
    case terminal
    case settings(SettingsCategory?)
}

/// RR-609: where the Workspace window is, for `app_status` and `close_workspace`.
struct RelayAppWorkspaceWindow: Equatable {
    enum State: String {
        /// Not on screen.
        case closed
        /// Under the notch: opening, or flying back to close.
        case docked
        /// A movable window, as it is once open.
        case detached
    }

    var state: State = .closed
    /// The selected tab while it is open: work, agents, notes or settings.
    var tab: String?

    var json: [String: Any] {
        ["state": state.rawValue, "open": state != .closed, "tab": tab.map { $0 as Any } ?? NSNull()]
    }
}

/// RR-609: what Relay Runner knows about releases, for `check_for_update`.
struct RelayAppUpdateStatus: Equatable {
    /// False outside the installed copy in Applications, where Sparkle does not run.
    var updaterAvailable = false
    var availableVersion: String?
    /// Why the latest check failed, if it did.
    var error: String?
}

/// What Relay App's commands need from the app beyond the session control and
/// the Relay Remote controller. `AppState` supplies the live closures; tests inject fakes.
struct RelayAppCommandHost {
    /// `app` (version, build), `permissions` and `relay_remote` (Remote mode), JSON-ready.
    var status: () -> [String: Any]
    /// Shows a surface the way the session wheel does. Returns why it could not, or nil.
    var navigate: (RelayAppDestination) -> String?
    var config: () -> AppConfig
    /// `AppState.saveConfig`, the path every Settings control saves through.
    var saveConfig: (AppConfig) -> Void
    /// Browses a registered project's board as `activate_project` does; never starts or focuses a session.
    var selectProject: @MainActor (_ projectID: String) async -> Result<String, RelayAppCommandError>
    var keepAwakeState: () -> KeepAwakeState
    /// `KeepAwakeController.toggle()`; false when a pending change ignores it.
    var toggleKeepAwake: () -> Bool
    /// RR-519: the four named agents in table order, whether each runs and which is active.
    var agents: () -> [SessionAgent.Status] = { [] }
    /// Saves the line an agent's card shows about its work. Returns why it could not, or nil.
    var setWorkingOn: (SessionAgent, String) -> String? = { _, _ in nil }
    /// RR-609: the session wheel's agent start, switch and stop path; false when the app refuses.
    var agentAction: (SessionWheelAgentAction) -> Bool = { _ in false }
    var notePhase: () -> MeetingNoteCoordinatorPhase = { .idle }
    /// The session wheel's Notetaker path; false when the app refuses.
    var noteAction: (SessionWheelNoteAction) -> Bool = { _ in false }
    var workspaceWindow: () -> RelayAppWorkspaceWindow = { .init() }
    /// The toggle's close: a detached window docks under the notch, then closes.
    var closeWorkspace: () -> Void = {}
    var updateStatus: () -> RelayAppUpdateStatus = { .init() }
    /// Asks Sparkle quietly whether a newer release exists and waits for its answer.
    var checkForUpdate: @MainActor () async -> RelayAppUpdateStatus = { .init() }
    /// Sparkle's install flow, as the Workspace's Update button starts it. Returns why it could not, or nil.
    var installUpdate: () -> String? = { "Updates are not available." }
    /// The Workspace's diagnostics export, written to a file instead of a save panel.
    var exportDiagnostics: @MainActor () async -> Result<URL, RelayAppCommandError> = {
        .failure(RelayAppCommandError("Diagnostics export is not available."))
    }
    /// RR-617: shows a snippet in the notch's card, never spoken.
    var showSnippet: (RelayRemoteSnippet, SessionAgent?) -> Void = { _, _ in }
    /// Loads a page in an agent's browser pane (the shown agent's when nil) and shows that pane.
    var openInBrowser: (URL, SessionAgent?) -> Void = { _, _ in }
    /// False once the app that supplies these closures is gone; every command then refuses.
    var isAvailable: () -> Bool = { true }
}

/// The app side of `RelayAppCommandHost`, held weakly so a command arriving
/// while Relay Runner quits reports that instead of a default value.
protocol RelayAppCommandOwner: AnyObject {
    var relayAppStatus: [String: Any] { get }
    /// Why the surface could not be shown, or nil once it is.
    func openRelayAppDestination(_ destination: RelayAppDestination) -> String?
    var relayAppConfig: AppConfig { get }
    func saveRelayAppConfig(_ config: AppConfig)
    @MainActor func selectRelayAppProject(_ projectID: String) async -> Result<String, RelayAppCommandError>
    var relayAppKeepAwakeState: KeepAwakeState { get }
    func toggleRelayAppKeepAwake() -> Bool
    var relayAppAgents: [SessionAgent.Status] { get }
    /// Why the line could not be saved, or nil once it is.
    func setRelayAppWorkingOn(_ agent: SessionAgent, _ description: String) -> String?
    func performRelayAppAgentAction(_ action: SessionWheelAgentAction) -> Bool
    var relayAppNotePhase: MeetingNoteCoordinatorPhase { get }
    func performRelayAppNoteAction(_ action: SessionWheelNoteAction) -> Bool
    var relayAppWorkspaceWindow: RelayAppWorkspaceWindow { get }
    func closeRelayAppWorkspace()
    var relayAppUpdateStatus: RelayAppUpdateStatus { get }
    @MainActor func checkRelayAppUpdate() async -> RelayAppUpdateStatus
    func installRelayAppUpdate() -> String?
    @MainActor func exportRelayAppDiagnostics() async -> Result<URL, RelayAppCommandError>
    /// RR-617: the notch's snippet card.
    func showRelayAppSnippet(_ snippet: RelayRemoteSnippet, agent: SessionAgent?)
    /// `agent`'s browser pane on the Agents page, showing `url`.
    func openRelayAppBrowser(_ url: URL, agent: SessionAgent?)
}

extension RelayAppCommandOwner {
    func openRelayAppBrowser(_ url: URL, agent: SessionAgent?) {}
}

extension RelayAppCommandHost {
    static let quittingMessage = "Relay Runner is quitting."

    /// Closures over a weakly held owner. A gone owner is the only quitting
    /// case: `navigate`'s nil still means the surface opened.
    init(weaklyHolding owner: some RelayAppCommandOwner) {
        self.init(
            status: { [weak owner] in owner?.relayAppStatus ?? [:] },
            navigate: { [weak owner] destination in
                guard let owner else { return Self.quittingMessage }
                return owner.openRelayAppDestination(destination)
            },
            config: { [weak owner] in owner?.relayAppConfig ?? AppConfig() },
            saveConfig: { [weak owner] in owner?.saveRelayAppConfig($0) },
            selectProject: { [weak owner] projectID in
                guard let owner else { return .failure(RelayAppCommandError(Self.quittingMessage)) }
                return await owner.selectRelayAppProject(projectID)
            },
            keepAwakeState: { [weak owner] in owner?.relayAppKeepAwakeState ?? .off },
            toggleKeepAwake: { [weak owner] in owner?.toggleRelayAppKeepAwake() ?? false },
            agents: { [weak owner] in owner?.relayAppAgents ?? [] },
            setWorkingOn: { [weak owner] agent, description in
                guard let owner else { return Self.quittingMessage }
                return owner.setRelayAppWorkingOn(agent, description)
            },
            agentAction: { [weak owner] in owner?.performRelayAppAgentAction($0) ?? false },
            notePhase: { [weak owner] in owner?.relayAppNotePhase ?? .idle },
            noteAction: { [weak owner] in owner?.performRelayAppNoteAction($0) ?? false },
            workspaceWindow: { [weak owner] in owner?.relayAppWorkspaceWindow ?? .init() },
            closeWorkspace: { [weak owner] in owner?.closeRelayAppWorkspace() },
            updateStatus: { [weak owner] in owner?.relayAppUpdateStatus ?? .init() },
            checkForUpdate: { [weak owner] in await owner?.checkRelayAppUpdate() ?? .init() },
            installUpdate: { [weak owner] in
                guard let owner else { return Self.quittingMessage }
                return owner.installRelayAppUpdate()
            },
            exportDiagnostics: { [weak owner] in
                guard let owner else { return .failure(RelayAppCommandError(Self.quittingMessage)) }
                return await owner.exportRelayAppDiagnostics()
            },
            showSnippet: { [weak owner] snippet, agent in owner?.showRelayAppSnippet(snippet, agent: agent) },
            openInBrowser: { [weak owner] url, agent in owner?.openRelayAppBrowser(url, agent: agent) },
            isAvailable: { [weak owner] in owner != nil }
        )
    }
}

/// Relay App (RR-459): the app's first-party command surface, reached through
/// `app_command` lines on the session-control socket from `relay-app-mcp`.
/// Each command returns structured JSON. Every command is idempotent or says
/// in its result what it changed; `end_session`, `relay_remote_unpair`,
/// `stop_agent` and `install_update` need `confirm: true`, as do a note start
/// that would end running sessions and a note cancel. Pairing is driven through `RelayRemoteController`
/// exactly as the Settings page drives it. Main-actor only.
@MainActor
final class RelayAppCommands {
    static let commandNames = [
        "app_status", "navigate", "get_settings", "set_settings",
        "list_projects", "select_project", "start_session", "end_session",
        "relay_remote_devices", "relay_remote_unpair", "relay_remote_begin_pairing",
        "relay_remote_pending_approval", "relay_remote_approve", "relay_remote_deny",
        "keep_awake", "set_working_on", "relay_remote_send_media", "send_snippet",
        "switch_agent", "stop_agent", "notetaker", "close_workspace",
        "check_for_update", "install_update", "export_diagnostics", "open_in_browser",
    ]

    /// RR-609: `notetaker`'s actions, as the Workspace and session wheel offer them.
    static let noteActions = ["start", "pause", "resume", "save", "cancel"]

    static let settingsPages: [String: SettingsCategory] = [
        "permissions": .permissions,
        "speech_to_text": .speechToText,
        "text_to_speech": .textToSpeech,
        "general": .general,
        "awareness": .awareness,
        "relay_remote": .relayRemote,
    ]

    private let host: RelayAppCommandHost
    private let session: RelaySessionControl
    private let remote: RelayRemoteController
    /// RR-588: the outbox `relay_remote_send_media` puts media in.
    private let media: RelayRemoteMedia?
    /// How long a pairing step may take to settle before its state is reported.
    var settleTimeout: TimeInterval = 10

    init(host: RelayAppCommandHost, session: RelaySessionControl, remote: RelayRemoteController,
         media: RelayRemoteMedia? = nil) {
        self.host = host
        self.session = session
        self.remote = remote
        self.media = media
    }

    /// One `app_command` line: `{"type":"app_command","id":…,"command":…,"arguments":{…}}`.
    func handle(_ object: [String: Any]) async -> Result<[String: Any], RelayAppCommandError> {
        guard let command = object["command"] as? String else {
            return .failure(RelayAppCommandError("app_command needs a command."))
        }
        guard let arguments = (object["arguments"] ?? [String: Any]()) as? [String: Any] else {
            return .failure(RelayAppCommandError("app_command arguments must be an object."))
        }
        return await run(command, arguments)
    }

    func run(_ command: String, _ arguments: [String: Any]) async -> Result<[String: Any], RelayAppCommandError> {
        guard host.isAvailable() else { return .failure(RelayAppCommandError(RelayAppCommandHost.quittingMessage)) }
        do {
            return .success(try await perform(command, Arguments(command: command, values: arguments)))
        } catch let error as RelayAppCommandError {
            return .failure(error)
        } catch {
            return .failure(RelayAppCommandError(error.localizedDescription))
        }
    }

    /// The `app_result` line answering request `id`.
    nonisolated static func encode(id: String, _ result: Result<[String: Any], RelayAppCommandError>) -> Data {
        var object: [String: Any] = ["type": "app_result", "id": id]
        switch result {
        case .success(let value):
            object["ok"] = true
            object["result"] = value
        case .failure(let error):
            object["ok"] = false
            object["error"] = error.message
        }
        var data = (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes]))
            ?? Data(#"{"error":"The result could not be encoded.","ok":false,"type":"app_result"}"#.utf8)
        data.append(0x0A)
        return data
    }

    // MARK: Commands

    private func perform(_ command: String, _ a: Arguments) async throws -> [String: Any] {
        switch command {
        case "app_status":
            try a.only([])
            return status()
        case "navigate":
            try a.only(["destination", "settings_page"])
            return try navigate(a)
        case "open_in_browser":
            try a.only(["url", "agent"])
            return try openInBrowser(a)
        case "get_settings":
            try a.only([])
            return ["settings": RelayAppSettings.effectiveJSON(host.config()), "read_only": RelayAppSettings.readOnly.sorted()]
        case "set_settings":
            try a.only(["settings"])
            guard let patch = a.values["settings"] as? [String: Any] else {
                throw RelayAppCommandError(#"set_settings needs settings, an object such as {"tts": {"rate": 1.2}}."#)
            }
            let current = host.config()
            let (next, changed) = try RelayAppSettings.applying(patch, to: current)
            if next != current { host.saveConfig(next) }
            return ["changed": changed, "settings": RelayAppSettings.effectiveJSON(host.config())]
        case "list_projects":
            try a.only([])
            return Self.json(session.perform(.listProjects))
        case "select_project":
            try a.only(["project_id"])
            let id = try a.requiredString("project_id")
            switch await host.selectProject(id) {
            case .success(let message): return ["message": message, "session": Self.json(session.perform(.state))]
            case .failure(let error): throw error
            }
        case "start_session":
            try a.only(["project_id", "agent"])
            let projectID = try a.requiredString("project_id")
            // RR-523: a session never starts without the user choosing its agent.
            let given = try a.string("agent")
            guard let agent = given.flatMap(SessionAgent.init(choice:)) else {
                let running = Set(host.agents().filter(\.isRunning).map(\.agent))
                throw RelayAppCommandError(SessionAgent.choiceRefusal(given: given, running: running))
            }
            let state = session.perform(.start, projectID: projectID, agent: agent)
            if let error = state.error { throw RelayAppCommandError(error) }
            return Self.json(state)
        case "end_session":
            try a.only(["confirm"])
            try a.requireConfirm("end_session ends every running session")
            let running = session.perform(.state).session != .noSession
            return ["ended": running, "session": Self.json(session.perform(.stop))]
        case "relay_remote_devices":
            try a.only([])
            await remote.refresh()
            return remoteDevices()
        case "relay_remote_unpair":
            try a.only(["device_id", "confirm"])
            return try unpair(a)
        case "relay_remote_begin_pairing":
            try a.only([])
            return try await beginPairing()
        case "relay_remote_pending_approval":
            try a.only([])
            return pendingApproval()
        case "relay_remote_approve":
            try a.only(["restrict_to_network"])
            guard let restrict = try a.bool("restrict_to_network") else {
                throw RelayAppCommandError("relay_remote_approve needs restrict_to_network: true limits the device to this Mac's home network and Tailscale; false allows it from anywhere.")
            }
            return try await decide(allow: true, restrictToNetwork: restrict)
        case "relay_remote_deny":
            try a.only([])
            return try await decide(allow: false, restrictToNetwork: false)
        case "set_working_on":
            try a.only(["agent", "description"])
            let given = try a.requiredString("agent")
            guard let agent = SessionAgent(choice: given) else {
                throw RelayAppCommandError("Unknown agent '\(given)'.")
            }
            let description = try a.requiredString("description")
                .split(whereSeparator: \.isWhitespace).joined(separator: " ")
            if let refusal = SessionAgent.workDescriptionRefusal(description) {
                throw RelayAppCommandError(refusal)
            }
            if let failure = host.setWorkingOn(agent, description) { throw RelayAppCommandError(failure) }
            return ["agent": agent.slug, "working_on": description]
        case "relay_remote_send_media":
            try a.only(["path", "caption", "agent"])
            return try await sendMedia(a)
        case "send_snippet":
            try a.only(["text", "title", "language", "agent"])
            return try await sendSnippet(a)
        case "keep_awake":
            try a.only(["on"])
            guard let on = try a.bool("on") else { throw RelayAppCommandError("keep_awake needs on: true or false.") }
            return try keepAwake(on: on)
        case "switch_agent":
            try a.only(["agent"])
            return try switchAgent(try a.agent())
        case "stop_agent":
            try a.only(["agent", "confirm"])
            let agent = try a.agent()
            try a.requireConfirm("stop_agent stops \(agent.name)'s session; its conversation is kept and resumes when it starts again")
            return try stopAgent(agent)
        case "notetaker":
            try a.only(["action", "confirm"])
            return try notetaker(a)
        case "close_workspace":
            try a.only([])
            let before = host.workspaceWindow()
            if before.state != .closed { host.closeWorkspace() }
            return ["closed": before.state != .closed, "was": before.json, "workspace": host.workspaceWindow().json]
        case "check_for_update":
            try a.only([])
            return try await checkForUpdate()
        case "install_update":
            try a.only(["confirm"])
            try a.requireConfirm("install_update installs the new release and relaunches Relay Runner, which stops every running session")
            return try installUpdate()
        case "export_diagnostics":
            try a.only([])
            switch await host.exportDiagnostics() {
            case .success(let url):
                return ["path": url.path, "message": "The support bundle is an allowlisted local event timeline without transcripts, repositories or credentials."]
            case .failure(let error): throw error
            }
        default:
            throw RelayAppCommandError("Unknown Relay App command '\(command)'. Commands: \(Self.commandNames.joined(separator: ", ")).")
        }
    }

    private func status() -> [String: Any] {
        remote.reloadDevices()
        var result = host.status()
        result["session"] = Self.json(session.perform(.state))
        var remoteInfo = result["relay_remote"] as? [String: Any] ?? [:]
        remoteInfo["paired_devices"] = remote.devices.count
        remoteInfo["remote_login"] = Self.name(remote.remoteLogin)
        remoteInfo["pairing"] = Self.name(remote.phase)
        result["relay_remote"] = remoteInfo
        result["keep_awake"] = Self.json(host.keepAwakeState())
        let agents = host.agents()
        result["agents"] = agents.map(\.json)
        // RR-609: the agent voice turns and replies go to, and the other surfaces' state.
        result["focused_agent"] = agents.first(where: \.isActive).map { $0.agent.slug as Any } ?? NSNull()
        result["notetaker"] = Self.json(host.notePhase())
        result["workspace"] = host.workspaceWindow().json
        let update = host.updateStatus()
        result["update"] = [
            "updater_available": update.updaterAvailable,
            "available_version": update.availableVersion.map { $0 as Any } ?? NSNull(),
        ]
        return result
    }

    private func navigate(_ a: Arguments) throws -> [String: Any] {
        let name = try a.requiredString("destination")
        let page = try a.string("settings_page")
        let destination: RelayAppDestination
        switch name {
        case "workspace": destination = .workspace
        case "notetaker": destination = .notetaker
        case "agents", "terminal": destination = .terminal
        case "settings":
            destination = .settings(try page.map { page in
                guard let category = Self.settingsPages[page] else {
                    throw RelayAppCommandError("Unknown settings_page '\(page)'. Pages: \(Self.settingsPages.keys.sorted().joined(separator: ", ")).")
                }
                return category
            })
        default:
            throw RelayAppCommandError("Unknown destination '\(name)'. Destinations: workspace, notetaker, agents, settings.")
        }
        if page != nil, name != "settings" {
            throw RelayAppCommandError("settings_page applies only to destination settings.")
        }
        if let reason = host.navigate(destination) { throw RelayAppCommandError(reason) }
        var result: [String: Any] = ["opened": name == "terminal" ? "agents" : name]
        if let page { result["settings_page"] = page }
        return result
    }

    /// The Agents page with `url` in its browser pane: a web address, or a
    /// local HTML file by path (user, 2026-12-15: show artifacts there).
    private func openInBrowser(_ a: Arguments) throws -> [String: Any] {
        let given = try a.requiredString("url").trimmingCharacters(in: .whitespacesAndNewlines)
        let url = try Self.browserURL(given)
        var agent: SessionAgent?
        if let named = try a.string("agent") {
            guard let known = SessionAgent(choice: named) else {
                throw RelayAppCommandError("Unknown agent '\(named)'. Choose Puck, Isabella, George or Sky.")
            }
            agent = known
        }
        if let reason = host.navigate(.terminal) { throw RelayAppCommandError(reason) }
        host.openInBrowser(url, agent)
        return ["opened": url.isFileURL ? url.path : url.absoluteString]
    }

    /// An http or https address, or an existing .html or .htm file given by
    /// absolute path, `~` path or file URL.
    static func browserURL(_ given: String) throws -> URL {
        var url: URL
        if given.hasPrefix("/") || given.hasPrefix("~") {
            url = URL(fileURLWithPath: (given as NSString).expandingTildeInPath)
        } else if let parsed = URL(string: given), parsed.scheme != nil {
            url = parsed
        } else {
            throw RelayAppCommandError("url must be an http or https address, or the absolute path of an HTML file.")
        }
        url = url.isFileURL ? url.standardizedFileURL : url
        guard AgentBrowser.opensHere(url) else {
            throw RelayAppCommandError("The browser pane opens http and https addresses and .html or .htm files; '\(given)' is neither.")
        }
        if url.isFileURL, !FileManager.default.fileExists(atPath: url.path) {
            throw RelayAppCommandError("No file at \(url.path).")
        }
        return url
    }

    // MARK: Relay Remote

    private func remoteDevices() -> [String: Any] {
        [
            "remote_login": Self.name(remote.remoteLogin),
            "devices": remote.devices.map(Self.json),
        ]
    }

    private func unpair(_ a: Arguments) throws -> [String: Any] {
        let id = try a.requiredString("device_id")
        try a.requireConfirm("relay_remote_unpair removes the device's access to this Mac")
        remote.reloadDevices()
        guard let device = remote.devices.first(where: { $0.id == id }) else {
            throw RelayAppCommandError("No paired device has id '\(id)'. Call relay_remote_devices for the list.")
        }
        remote.unpair(device)
        if remote.devices.contains(where: { $0.id == id }) {
            throw RelayAppCommandError(remote.errorMessage ?? "Relay Runner could not unpair \(device.name).")
        }
        return ["unpaired": id, "devices": remote.devices.map(Self.json)]
    }

    private func beginPairing() async throws -> [String: Any] {
        switch remote.phase {
        case .showingCode(let code):
            return Self.json(code, started: false)
        case .confirming:
            throw RelayAppCommandError("A device is already waiting for approval. Call relay_remote_pending_approval, then relay_remote_approve or relay_remote_deny.")
        case .starting:
            break
        case .idle, .finished:
            remote.dismissOutcome()
            remote.beginPairing()
        }
        await settle { phase in
            if case .showingCode = phase { return true }
            return phase == .idle
        }
        guard case .showingCode(let code) = remote.phase else {
            throw RelayAppCommandError(remote.errorMessage ?? "Pairing did not start within \(Int(settleTimeout)) seconds.")
        }
        var result = Self.json(code, started: true)
        // The phone scans the code, so show it where the Settings page draws it.
        if let reason = host.navigate(.settings(.relayRemote)) {
            result["qr_code"] = "Not shown: \(reason) Open Settings > Relay Remote to show it."
        }
        return result
    }

    private func pendingApproval() -> [String: Any] {
        guard case .confirming(let request) = remote.phase else {
            var result: [String: Any] = ["pending": false, "pairing": Self.name(remote.phase)]
            if case .finished(let outcome) = remote.phase { result.merge(Self.json(outcome)) { $1 } }
            return result
        }
        return [
            "pending": true,
            "device_id": request.deviceID,
            "device_name": request.deviceName,
            "fingerprint": request.fingerprint,
        ]
    }

    private func decide(allow: Bool, restrictToNetwork: Bool) async throws -> [String: Any] {
        guard case .confirming(let request) = remote.phase else {
            var reason = "No device is waiting for approval (pairing is \(Self.name(remote.phase)))."
            if case .finished(let outcome) = remote.phase { reason += " The last attempt ended \(Self.json(outcome)["outcome"] ?? "")." }
            throw RelayAppCommandError(reason)
        }
        if allow { remote.restrictToNetwork = restrictToNetwork }
        remote.decide(allow: allow)
        await settle { phase in
            if case .finished = phase { return true }
            return phase == .idle
        }
        guard case .finished(let outcome) = remote.phase else {
            throw RelayAppCommandError("The pairing decision did not finish within \(Int(settleTimeout)) seconds; check relay_remote_pending_approval.")
        }
        if case .failed(let message) = outcome { throw RelayAppCommandError(message) }
        var result = Self.json(outcome)
        result["device_id"] = request.deviceID
        if let device = remote.devices.first(where: { $0.id == request.deviceID }) {
            result["device"] = Self.json(device)
        }
        return result
    }

    private func settle(until done: (RelayRemoteController.Phase) -> Bool) async {
        let deadline = Date().addingTimeInterval(settleTimeout)
        while !done(remote.phase), Date() < deadline {
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
    }

    /// RR-588: one image, GIF or video for the paired phone, shown in `agent`'s
    /// conversation (the calling session's, which relay-app-mcp fills in).
    private func sendMedia(_ a: Arguments) async throws -> [String: Any] {
        let path = try a.requiredString("path")
        let caption = try a.optionalText("caption")
        var agent: SessionAgent?
        if let given = try a.string("agent") {
            guard let known = SessionAgent(choice: given) else {
                throw RelayAppCommandError("Unknown agent '\(given)'. Choose Puck, Isabella, George or Sky.")
            }
            agent = known
        }
        guard let media else { throw RelayAppCommandError("Sending media to Relay Remote is not available.") }
        let sent: RelayRemoteMedia.Sent
        do {
            sent = try await media.send(path: path, caption: caption, agent: agent?.slug)
        } catch let refusal as RelayRemoteMediaFile.Refusal {
            throw RelayAppCommandError(refusal.message)
        }
        let message: String
        switch sent.delivery {
        case .delivered: message = "The phone has it and shows it in the conversation."
        case .sending: message = "The phone is receiving it. It stays on this Mac until the phone confirms it."
        case .queued: message = "No phone has taken it yet. It waits on this Mac for up to 24 hours and goes out when the phone next connects."
        }
        var result: [String: Any] = [
            "status": sent.delivery.rawValue,
            "media_id": sent.header.mediaId,
            "kind": sent.header.kind.rawValue,
            "filename": sent.header.filename,
            "byte_size": sent.header.byteSize,
            "message": message,
        ]
        if let agent { result["agent"] = agent.slug }
        return result
    }

    /// RR-617: text the user can copy, never spoken: shown at once in the
    /// notch's card on the Mac, and sent to `agent`'s conversation on the
    /// phone through the media outbox, queued while no phone is connected.
    private func sendSnippet(_ a: Arguments) async throws -> [String: Any] {
        guard let text = try a.optionalText("text") else { throw RelayAppCommandError("send_snippet needs text.") }
        let title = try a.optionalText("title")
        let language = try a.optionalText("language")
        var agent: SessionAgent?
        if let given = try a.string("agent") {
            guard let known = SessionAgent(choice: given) else {
                throw RelayAppCommandError("Unknown agent '\(given)'. Choose Puck, Isabella, George or Sky.")
            }
            agent = known
        }
        let snippet: RelayRemoteSnippet
        do {
            snippet = try RelayRemoteSnippet(text: text, title: title, language: language)
        } catch let refusal as RelayRemoteMediaFile.Refusal {
            throw RelayAppCommandError(refusal.message)
        }
        host.showSnippet(snippet, agent)
        guard let media else { throw RelayAppCommandError("Sending snippets to Relay Remote is not available.") }
        let sent: RelayRemoteMedia.Sent
        do {
            sent = try await media.send(snippet, agent: agent?.slug)
        } catch let refusal as RelayRemoteMediaFile.Refusal {
            throw RelayAppCommandError(refusal.message)
        }
        let phone: String
        switch sent.delivery {
        case .delivered: phone = "The phone has it in the conversation, with Copy."
        case .sending: phone = "The phone is receiving it. It stays on this Mac until the phone confirms it."
        case .queued: phone = "No phone has taken it yet. It waits on this Mac for up to 24 hours and goes out when the phone next connects."
        }
        var result: [String: Any] = [
            "status": sent.delivery.rawValue,
            "media_id": sent.header.mediaId,
            "byte_size": sent.header.byteSize,
            "shown_on_mac": true,
            "spoken": false,
            "message": "Shown in the notch on the Mac with Copy. \(phone) Nothing was spoken: say only what you sent, such as \"I've sent you the command to copy\".",
        ]
        if let agent { result["agent"] = agent.slug }
        if let title = snippet.title { result["title"] = title }
        return result
    }

    // MARK: Agents

    private func switchAgent(_ agent: SessionAgent) throws -> [String: Any] {
        let statuses = host.agents()
        guard statuses.contains(where: { $0.agent == agent && $0.isRunning }) else {
            throw RelayAppCommandError(Self.notRunning(agent, statuses))
        }
        let changed = !statuses.contains { $0.agent == agent && $0.isActive }
        if changed, !host.agentAction(.switchTo(agent)) {
            throw RelayAppCommandError("Relay Runner could not switch to \(agent.name).")
        }
        return ["agent": agent.slug, "changed": changed, "agents": host.agents().map(\.json)]
    }

    private func stopAgent(_ agent: SessionAgent) throws -> [String: Any] {
        let running = host.agents().contains { $0.agent == agent && $0.isRunning }
        if running, !host.agentAction(.stop(agent)) {
            throw RelayAppCommandError("Relay Runner could not stop \(agent.name).")
        }
        return ["agent": agent.slug, "stopped": running, "agents": host.agents().map(\.json)]
    }

    private static func notRunning(_ agent: SessionAgent, _ statuses: [SessionAgent.Status]) -> String {
        let running = statuses.filter(\.isRunning).map(\.agent.name)
        return "\(agent.name) is not running. Running: \(running.isEmpty ? "none" : running.joined(separator: ", ")). Start it with start_session."
    }

    // MARK: Notetaker

    private func notetaker(_ a: Arguments) throws -> [String: Any] {
        let action = try a.requiredString("action")
        guard Self.noteActions.contains(action) else {
            throw RelayAppCommandError("Unknown notetaker action '\(action)'. Actions: \(Self.noteActions.joined(separator: ", ")).")
        }
        let phase = host.notePhase()
        let wheel: SessionWheelNoteAction?
        switch (action, phase) {
        case ("start", .idle), ("start", .saved):
            if session.perform(.state).session != .noSession {
                try a.requireConfirm("starting a note ends every running agent session, this one included, as the Workspace's Start Notetaker does")
            }
            wheel = .recording
        case ("start", .preparing), ("start", .recording), ("start", .paused),
             ("pause", .paused), ("resume", .recording),
             ("save", .transcribing), ("save", .stopping):
            wheel = nil
        case ("pause", .recording), ("resume", .paused):
            wheel = .pause
        case ("save", .recording), ("save", .paused):
            wheel = .recording
        case ("cancel", _) where SessionWheelNoteAction.cancel.isEnabled(for: phase):
            try a.requireConfirm("cancel discards the note in progress")
            wheel = .cancel
        default:
            throw RelayAppCommandError("The Notetaker cannot \(action) while it is \(phase.rawValue).")
        }
        if let wheel, !host.noteAction(wheel) {
            throw RelayAppCommandError("Relay Runner could not \(action) the Notetaker.")
        }
        var result = Self.json(host.notePhase())
        result["action"] = action
        result["changed"] = wheel != nil
        return result
    }

    static func json(_ phase: MeetingNoteCoordinatorPhase) -> [String: Any] {
        ["phase": phase.rawValue, "taking_notes": phase.ownsForeground]
    }

    // MARK: Updates

    private func checkForUpdate() async throws -> [String: Any] {
        guard host.updateStatus().updaterAvailable else { throw RelayAppCommandError(Self.updaterUnavailable) }
        let status = await host.checkForUpdate()
        if let error = status.error { throw RelayAppCommandError("The update check failed: \(error)") }
        var result = host.status()["app"] as? [String: Any] ?? [:]
        result["update_available"] = status.availableVersion != nil
        result["available_version"] = status.availableVersion.map { $0 as Any } ?? NSNull()
        return result
    }

    private func installUpdate() throws -> [String: Any] {
        let status = host.updateStatus()
        guard status.updaterAvailable else { throw RelayAppCommandError(Self.updaterUnavailable) }
        guard let version = status.availableVersion else {
            throw RelayAppCommandError("No update is available. Call check_for_update first.")
        }
        if let reason = host.installUpdate() { throw RelayAppCommandError(reason) }
        return [
            "started": true,
            "available_version": version,
            "message": "Sparkle's update window is showing \(version). The user confirms Install there, then Relay Runner relaunches.",
        ]
    }

    nonisolated static let updaterUnavailable = "Updates run only in the installed Relay Runner in Applications."

    // MARK: Keep Awake

    private func keepAwake(on: Bool) throws -> [String: Any] {
        let before = host.keepAwakeState()
        var changed = false
        switch (on, before) {
        case (_, .enabling), (_, .disabling):
            break // Pending: a toggle is ignored until it settles, so report it.
        case (true, .on), (true, .awaitingApproval), (false, .off), (false, .failed):
            break
        case (true, .restoreNeeded):
            throw RelayAppCommandError("Relay Runner must restore system sleep before Keep Awake can turn on. Call keep_awake with on: false first.")
        default:
            changed = host.toggleKeepAwake()
        }
        var result = Self.json(host.keepAwakeState())
        result["changed"] = changed
        return result
    }

    // MARK: JSON

    static func json(_ state: SessionState) -> [String: Any] {
        guard let line = try? FrameCodec.encode(.sessionState(state)),
              var object = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any] else { return [:] }
        object["type"] = nil
        return object
    }

    static func json(_ state: KeepAwakeState) -> [String: Any] {
        let name: String
        switch state {
        case .off: name = "off"
        case .enabling: name = "enabling"
        case .awaitingApproval: name = "awaiting_approval"
        case .on: name = "on"
        case .disabling: name = "disabling"
        case .failed: name = "failed"
        case .restoreNeeded: name = "restore_needed"
        }
        return [
            "state": name,
            "on": state.isOn,
            "pending": state.isPending || state == .awaitingApproval,
            "status": state.status,
        ]
    }

    static func json(_ device: RelayRemoteController.Device) -> [String: Any] {
        [
            "device_id": device.id,
            "name": device.name,
            "fingerprint": device.fingerprint,
            "restricted_to_network": device.restrictedToNetwork,
        ]
    }

    static func json(_ outcome: RelayRemotePairingOutcome) -> [String: Any] {
        switch outcome {
        case .paired(let name): return ["outcome": "paired", "device_name": name]
        case .denied: return ["outcome": "denied"]
        case .expired: return ["outcome": "expired"]
        case .cancelled: return ["outcome": "cancelled"]
        case .failed(let message): return ["outcome": "failed", "error": message]
        }
    }

    /// The payload's non-secret fields; the pairing key and token stay in the QR code.
    static func json(_ code: RelayRemoteController.PairingCode, started: Bool) -> [String: Any] {
        [
            "pairing": "showing_code",
            "started": started,
            "pairing_id": code.details.pairingID,
            "user": code.details.user,
            "hosts": code.details.hosts,
            "port": code.details.port,
            "expires_at": ISO8601DateFormatter().string(from: code.expiresAt),
            "expires_in_seconds": max(0, Int(code.expiresAt.timeIntervalSinceNow)),
            "qr_code": "Shown on Settings > Relay Remote. Scan it with the Relay Remote app; its one-time pairing key and token are never returned here.",
        ]
    }

    nonisolated static func permissions(_ status: (PermissionKind) -> PermissionStatus) -> [String: String] {
        var result: [String: String] = [:]
        for kind in PermissionKind.allCases {
            let key: String
            switch kind {
            case .microphone: key = "microphone"
            case .accessibility: key = "accessibility"
            case .inputMonitoring: key = "input_monitoring"
            case .screenRecording: key = "screen_recording"
            case .camera: key = "camera"
            }
            switch status(kind) {
            case .granted: result[key] = "granted"
            case .denied: result[key] = "denied"
            case .notDetermined: result[key] = "not_determined"
            case .restricted: result[key] = "restricted"
            }
        }
        return result
    }

    static func name(_ login: RelayRemoteController.RemoteLoginState) -> String {
        switch login {
        case .checking: return "checking"
        case .available: return "available"
        case .unavailable: return "unavailable"
        }
    }

    static func name(_ phase: RelayRemoteController.Phase) -> String {
        switch phase {
        case .idle: return "idle"
        case .starting: return "starting"
        case .showingCode: return "showing_code"
        case .confirming: return "awaiting_approval"
        case .finished: return "finished"
        }
    }
}

/// A command's arguments, with strict key and type checks.
private struct Arguments {
    let command: String
    let values: [String: Any]

    func only(_ allowed: Set<String>) throws {
        let unknown = Set(values.keys).subtracting(allowed).sorted()
        guard unknown.isEmpty else {
            let accepted = allowed.isEmpty ? "no arguments" : allowed.sorted().joined(separator: ", ")
            throw RelayAppCommandError("\(command) does not accept \(unknown.joined(separator: ", ")); it takes \(accepted).")
        }
    }

    func string(_ key: String) throws -> String? {
        guard let value = values[key] else { return nil }
        guard let text = value as? String, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw RelayAppCommandError("\(key) must be a non-empty string.")
        }
        return text
    }

    /// A string that may be empty; nil when absent.
    func optionalText(_ key: String) throws -> String? {
        guard let value = values[key] else { return nil }
        guard let text = value as? String else { throw RelayAppCommandError("\(key) must be a string.") }
        return text
    }

    func requiredString(_ key: String) throws -> String {
        guard let text = try string(key) else { throw RelayAppCommandError("\(command) needs \(key).") }
        return text
    }

    func bool(_ key: String) throws -> Bool? {
        guard let value = values[key] else { return nil }
        guard let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else {
            throw RelayAppCommandError("\(key) must be true or false.")
        }
        return number.boolValue
    }

    /// One of the four named agents, by slug or name.
    func agent() throws -> SessionAgent {
        let given = try requiredString("agent")
        guard let agent = SessionAgent(choice: given) else {
            throw RelayAppCommandError("Unknown agent '\(given)'. Choose Puck, Isabella, George or Sky.")
        }
        return agent
    }

    func requireConfirm(_ effect: String) throws {
        guard try bool("confirm") == true else {
            throw RelayAppCommandError("Refused: \(effect). Pass confirm: true to proceed.")
        }
    }
}
