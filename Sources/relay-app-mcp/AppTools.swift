import Foundation

/// One request-reply exchange per call with Relay Runner.app's command socket:
/// `{"type":"app_command","id":…,"command":…,"arguments":{…}}` out, the
/// matching `{"type":"app_result","id":…,"ok":…}` back. Lines the socket
/// pushes to other clients (`session_state`) are skipped.
struct AppControlClient {
    /// Per account (RR-574), matching the app's `RelayRuntimePath.sessionControlSocket`.
    static let defaultSocketPath = "/tmp/relay_session_control-\(getuid()).sock"
    private static let maxReplyBytes = 4 * 1024 * 1024

    var path = ProcessInfo.processInfo.environment["RELAY_SESSION_CONTROL_SOCKET_PATH"] ?? AppControlClient.defaultSocketPath
    /// Pairing steps wait up to 10 s in the app, and a project switch can take a few seconds.
    var timeoutSeconds = 45

    func call(_ command: String, arguments: [String: Any]) throws -> [String: Any] {
        guard let fd = UnixSocket.connect(path) else {
            throw MCPToolError(message: "Relay Runner is not running: nothing is listening on \(path). Open Relay Runner, then retry.")
        }
        defer { close(fd) }
        var timeout = timeval(tv_sec: timeoutSeconds, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))

        let id = UUID().uuidString.lowercased()
        let request: [String: Any] = ["type": "app_command", "id": id, "command": command, "arguments": arguments]
        guard var line = try? JSONSerialization.data(withJSONObject: request, options: [.sortedKeys]) else {
            throw MCPToolError(message: "\(command) arguments could not be encoded as JSON.")
        }
        line.append(0x0A)
        guard UnixSocket.writeAll(fd, line) else {
            throw MCPToolError(message: "Relay Runner closed the connection before \(command) was sent.")
        }

        var buffer = Data()
        var chunk = [UInt8](repeating: 0, count: 16 * 1024)
        while buffer.count <= Self.maxReplyBytes {
            while let newline = buffer.firstIndex(of: 0x0A) {
                let reply = Data(buffer[buffer.startIndex..<newline])
                buffer = Data(buffer[buffer.index(after: newline)...])
                guard let object = (try? JSONSerialization.jsonObject(with: reply)) as? [String: Any],
                      object["type"] as? String == "app_result", object["id"] as? String == id else { continue }
                guard object["ok"] as? Bool == true else {
                    throw MCPToolError(message: object["error"] as? String ?? "Relay Runner refused \(command).")
                }
                return object["result"] as? [String: Any] ?? [:]
            }
            let count = Darwin.read(fd, &chunk, chunk.count)
            if count < 0, errno == EINTR { continue }
            if count < 0, errno == EAGAIN || errno == EWOULDBLOCK {
                throw MCPToolError(message: "Relay Runner did not answer \(command) within \(timeoutSeconds) seconds. Update Relay Runner if it predates Relay App.")
            }
            guard count > 0 else { break }
            buffer.append(contentsOf: chunk[0..<count])
        }
        throw MCPToolError(message: "Relay Runner closed the connection without answering \(command).")
    }
}

/// One Relay App tool: validates what it can locally, then forwards the call
/// as the app command of the same name and returns the result as JSON text.
struct AppTool: MCPTool {
    let name: String
    let description: String
    let properties: [String: Any]
    var required: [String] = []
    /// Destructive tools refuse here, before anything reaches the app, unless `confirm` is true.
    var requiresConfirm = false
    /// The tool acts for the calling agent: `agent` is the session's own
    /// (`sessionAgent`), never an argument the caller chooses.
    var forSessionAgent = false
    /// RR-588: an `agent` the caller leaves out is the session's own.
    var defaultsToSessionAgent = false
    var sessionAgent: String? = nil
    /// RR-617: refuses bad arguments here, before anything reaches the app.
    var validate: (([String: Any]) throws -> Void)? = nil
    let client: AppControlClient

    var inputSchema: [String: Any] {
        var properties = properties
        if requiresConfirm {
            properties["confirm"] = ["type": "boolean", "description": "Must be true: this tool is destructive and refuses otherwise."]
        }
        return [
            "type": "object",
            "properties": properties,
            "required": required + (requiresConfirm ? ["confirm"] : []),
            "additionalProperties": false,
        ]
    }

    func call(arguments: [String: Any]) async throws -> [[String: Any]] {
        if requiresConfirm, (arguments["confirm"] as? NSNumber).map({ CFGetTypeID($0) == CFBooleanGetTypeID() && $0.boolValue }) != true {
            throw MCPToolError(message: "Refused: \(name) is destructive. Ask the user if unsure, then pass confirm: true.")
        }
        try validate?(arguments)
        var arguments = arguments
        if forSessionAgent {
            guard let agent = sessionAgent, !agent.isEmpty else {
                throw MCPToolError(message: "\(name) works only in an agent session Relay Runner started.")
            }
            arguments["agent"] = agent
        } else if defaultsToSessionAgent, arguments["agent"] == nil, let agent = sessionAgent, !agent.isEmpty {
            arguments["agent"] = agent
        }
        let result = try client.call(name, arguments: arguments)
        let data = try JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        return [["type": "text", "text": String(decoding: data, as: UTF8.self)]]
    }
}

enum AppTools {
    /// `SessionAgent.workDescriptionLimit` in the app, which refuses longer text.
    private static let workingOnLimit = 40
    /// RR-617: `RelayRemoteProtocol.maxSnippetBytes`, the most UTF-8 bytes of one snippet.
    static let snippetLimit = 64 * 1024
    static let snippetTitleLimit = 80

    /// RR-617: `send_snippet`'s own checks; the app checks again.
    static func checkSnippet(_ arguments: [String: Any]) throws {
        guard let text = arguments["text"] as? String else {
            throw MCPToolError(message: "send_snippet needs text: the command, code or text the user should copy.")
        }
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw MCPToolError(message: "Refused: text is empty. Send the command, code or text the user should copy.")
        }
        guard text.utf8.count <= snippetLimit else {
            throw MCPToolError(message: "Refused: text is \(text.utf8.count) bytes; a snippet can be at most \(snippetLimit) bytes (64 KB). Split it into several snippets.")
        }
    }

    private static let settingsPages = ["permissions", "speech_to_text", "text_to_speech", "general", "awareness", "relay_remote"]

    /// `sessionAgent` is the agent this server's session belongs to, if any.
    static func all(
        client: AppControlClient,
        sessionAgent: String? = ProcessInfo.processInfo.environment["RELAY_SESSION_AGENT"]
    ) -> [AppTool] {
        [
            AppTool(
                name: "app_status",
                description: "Report Relay Runner's state as JSON: app version and build, the session (state, project), the four named agents (name, slug, whether each is running, which is active) and focused_agent (the one voice turns and replies go to), the Notetaker phase, the Workspace window (closed, docked under the notch or detached, and its tab), whether an update is known to be available, Relay Remote (Remote mode, paired device count, Remote Login, pairing phase), privacy permissions and Keep Awake. Read-only.",
                properties: [:],
                client: client
            ),
            AppTool(
                name: "navigate",
                description: "Show a Relay Runner surface: the Workspace board, the Notetaker, the session Terminal, or Settings, optionally on a specific page. Idempotent; it only opens or focuses the surface. close_workspace closes it.",
                properties: [
                    "destination": ["type": "string", "enum": ["workspace", "notetaker", "agents", "terminal", "settings"]],
                    "settings_page": ["type": "string", "enum": settingsPages, "description": "Only with destination settings. speech_to_text opens the Transcription page, text_to_speech the Speech page and awareness the Interface page; without a page Settings opens on General."],
                ],
                required: ["destination"],
                client: client
            ),
            AppTool(
                name: "open_in_browser",
                description: "Show a page in an agent's browser pane on Relay Runner's Agents page, beside its chat: an artifact, a local HTML file you made, or any web page. Each agent has its own browser. Opens the Agents page and switches that agent's right side to Browser. Takes an http or https address, or the absolute path of an existing .html or .htm file; anything else is refused. The pane keeps its own sign-ins, separate from the user's browser.",
                properties: [
                    "url": ["type": "string", "minLength": 1, "description": "An http or https address, or an absolute path to an .html or .htm file."],
                    "agent": ["type": "string", "description": "Whose browser: puck, isabella, george or sky. Defaults to this session's agent."],
                ],
                required: ["url"],
                defaultsToSessionAgent: true,
                sessionAgent: sessionAgent,
                client: client
            ),
            AppTool(
                name: "get_settings",
                description: "Read Relay Runner's effective settings (config.toml) as JSON sections stt, tts, general, awareness and agents (each named agent's work_style: auto, direct or orchestrated), plus the keys Relay Runner records itself. Read-only; contains no credentials.",
                properties: [:],
                client: client
            ),
            AppTool(
                name: "set_settings",
                description: "Apply a partial settings update through the same path Settings saves each change through, which also hot-reloads running services. Pass only the keys to change, e.g. {\"tts\": {\"rate\": 1.2}} or {\"agents\": {\"puck\": {\"work_style\": \"direct\"}}}. Unknown keys, wrong types and values the current provider or model cannot use are refused, never coerced. Idempotent: returns the changed keys (empty when nothing changed) and the effective settings.",
                properties: [
                    "settings": ["type": "object", "description": "Sections (stt, tts, general, awareness, agents) mapping setting names to new values. Call get_settings for the names."],
                ],
                required: ["settings"],
                client: client
            ),
            AppTool(
                name: "list_projects",
                description: "List the projects registered on this Mac (id, name, availability) with the current session state. Read-only.",
                properties: [:],
                client: client
            ),
            AppTool(
                name: "select_project",
                description: "Open a registered project's board as activate_project does. Never starts, focuses or stops a session.",
                properties: ["project_id": ["type": "string", "description": "An id from list_projects."]],
                required: ["project_id"],
                client: client
            ),
            AppTool(
                name: "start_session",
                description: "Start an agent (Puck, Isabella, George or Sky) for a registered project as choosing it from the Workspace Start Session menu does, using the Mac's provider defaults; it resumes that agent's conversation. agent is required: when the user has not said which agent, ask them before calling; app_status lists which agents are running. Without agent, or with an unknown one, the call is refused with the four agents and which run. Starting an agent that already runs in that project only reports it; another agent starts beside the running ones; while another project runs it is refused with that project's name. Returns the session state; poll app_status until session is ready.",
                properties: [
                    "project_id": ["type": "string", "description": "An id from list_projects."],
                    "agent": ["type": "string",
                              "description": "The agent to start: puck, isabella, george or sky (its name also works). Ask the user when they have not said."],
                ],
                required: ["project_id", "agent"],
                client: client
            ),
            AppTool(
                name: "end_session",
                description: "End every running session, as the menu's End Session does. Destructive: requires confirm: true. Reports whether anything was running.",
                properties: [:],
                requiresConfirm: true,
                client: client
            ),
            AppTool(
                name: "switch_agent",
                description: "Make a running agent the one the user talks to, as the session wheel's \"Switch to <agent>\" does: voice turns, replies and speech go to it next. Idempotent: switching to the focused agent changes nothing. An agent that is not running is refused; start it with start_session.",
                properties: ["agent": ["type": "string", "description": "puck, isabella, george or sky (its name also works)."]],
                required: ["agent"],
                client: client
            ),
            AppTool(
                name: "stop_agent",
                description: "Stop one running agent, as the session wheel's \"Stop <agent>\" does; the others keep running. Its conversation is kept and resumes when start_session starts it again. Destructive: requires confirm: true. Reports whether it was running. end_session stops every agent.",
                properties: ["agent": ["type": "string", "description": "puck, isabella, george or sky (its name also works)."]],
                required: ["agent"],
                requiresConfirm: true,
                client: client
            ),
            AppTool(
                name: "notetaker",
                description: "Drive the Notetaker as the Workspace and session wheel do: start a note, pause or resume it, save it (stop and keep it), or cancel it (discard it). Agents keep running during a note: nothing Relay says is heard and the Mac's microphone cannot be used to talk to them until it is saved or cancelled, while typed and phone messages still arrive. cancel needs confirm: true. Idempotent where it can be: pausing a paused note changes nothing. Returns the phase (idle, preparing, recording, paused, transcribing, stopping, cancelling, saved, interrupted, error); poll app_status as it moves on.",
                properties: [
                    "action": ["type": "string", "enum": ["start", "pause", "resume", "save", "cancel"]],
                    "confirm": ["type": "boolean", "description": "Needed for cancel. Pass it only when the user asked to discard the note."],
                ],
                required: ["action"],
                client: client
            ),
            AppTool(
                name: "close_workspace",
                description: "Close the Workspace window as the toggle does: a detached window docks back under the notch, then closes. It never ends a session. Idempotent: reports whether it was open. navigate opens it again.",
                properties: [:],
                client: client
            ),
            AppTool(
                name: "check_for_update",
                description: "Ask quietly whether a newer Relay Runner release exists, without showing any window. Returns the installed version and build, update_available and available_version. Only the installed copy in Applications can check.",
                properties: [:],
                client: client
            ),
            AppTool(
                name: "install_update",
                description: "Install the release check_for_update found, as the Workspace's Update button does: Sparkle's update window opens and the user confirms Install there, then Relay Runner relaunches, which stops every running session. Destructive: requires confirm: true; call it only when the user asked to install.",
                properties: [:],
                requiresConfirm: true,
                client: client
            ),
            AppTool(
                name: "export_diagnostics",
                description: "Export the diagnostics support bundle the Workspace offers (an allowlisted local event timeline without transcripts, repositories or credentials) to a zip file, with no save panel. Returns its path; nothing is uploaded.",
                properties: [:],
                client: client
            ),
            AppTool(
                name: "relay_remote_devices",
                description: "List the phones paired with Relay Remote (id, name, key fingerprint, whether limited to the home network and Tailscale) and whether Remote Login is on. Read-only.",
                properties: [:],
                client: client
            ),
            AppTool(
                name: "relay_remote_unpair",
                description: "Remove a paired phone's access to this Mac, as the Settings Unpair button does. Destructive: requires confirm: true.",
                properties: ["device_id": ["type": "string", "description": "An id from relay_remote_devices."]],
                required: ["device_id"],
                requiresConfirm: true,
                client: client
            ),
            AppTool(
                name: "relay_remote_begin_pairing",
                description: "Start pairing a phone, as Settings > Relay Remote's Pair button does, and show the QR code on that page for the Relay Remote app to scan. Returns the pairing id, hosts, port and expiry; the one-time key and token stay in the QR code. Idempotent while a code is showing.",
                properties: [:],
                client: client
            ),
            AppTool(
                name: "relay_remote_pending_approval",
                description: "Report whether a phone that scanned the code is waiting for approval, with its name, id and key fingerprint, or how the last attempt ended. Read-only.",
                properties: [:],
                client: client
            ),
            AppTool(
                name: "relay_remote_approve",
                description: "Approve the phone waiting for approval, as the Settings Allow button does. Only approve a device the user expects. restrict_to_network: true is the \"Only from my home network and Tailscale\" option.",
                properties: ["restrict_to_network": ["type": "boolean", "description": "true limits the device to this Mac's home network and Tailscale; false allows it from anywhere."]],
                required: ["restrict_to_network"],
                client: client
            ),
            AppTool(
                name: "relay_remote_deny",
                description: "Decline the phone waiting for approval, as the Settings Deny button does.",
                properties: [:],
                client: client
            ),
            AppTool(
                name: "set_working_on",
                description: "Set the description your agent card in Relay Runner shows: three or four words naming what you are working on, at most \(workingOnLimit) characters, e.g. \"Settings dropdown dividers\". The card already shows \"Currently working on\" above it, so do not repeat that or start with a verb like \"Working on\". Call it when you start a piece of work or move to a different one; not again while the work is the same, and not for questions or small talk. More than four words or more than \(workingOnLimit) characters is refused: shorten it to three or four words and call set_working_on again straight away.",
                properties: ["description": ["type": "string", "maxLength": workingOnLimit]],
                required: ["description"],
                forSessionAgent: true,
                sessionAgent: sessionAgent,
                client: client
            ),
            AppTool(
                name: "relay_remote_send_media",
                description: "Send the user one image, GIF or video on the Relay Remote iPhone app, shown in your conversation there with an optional caption: a screenshot of a change, a relay-vision recording of an animation, a design capture. Use it when the user is away from the Mac on the phone. Accepts PNG, JPEG, HEIC and GIF images up to 20 MB and MP4 or MOV video in H.264 or HEVC up to 100 MB, from the user's home or temporary folders; GPS is removed from images. Returns status delivered (the phone has it), sending (the phone is receiving it) or queued (no phone took it yet; it waits up to 24 hours and goes out when the phone next connects). Anything else is refused with the reason.",
                properties: [
                    "path": ["type": "string", "description": "Absolute path of one file, e.g. the mp4 relay-vision record returned."],
                    "caption": ["type": "string", "maxLength": 500, "description": "Optional short text shown under it."],
                    "agent": ["type": "string", "description": "The conversation it appears in: puck, isabella, george or sky. Defaults to this session's agent."],
                ],
                required: ["path"],
                defaultsToSessionAgent: true,
                sessionAgent: sessionAgent,
                client: client
            ),
            AppTool(
                name: "send_snippet",
                description: "Send the user text to copy that is never spoken: a command, code, a path, an id, a link, anything they must paste. It shows at once in the notch on the Mac as a card with Copy, and in your conversation on the Relay Remote iPhone app as a monospaced block with Copy; web links in it get a preview card. Your spoken reply should only say what you sent, e.g. \"I've sent you the command to copy\", never read it out. text goes exactly as given, up to 64 KB; empty text is refused. Returns status delivered (the phone has it), sending (the phone is receiving it) or queued (no phone took it yet; it waits up to 24 hours and goes out when the phone next connects).",
                properties: [
                    "text": ["type": "string", "minLength": 1, "description": "The exact text to copy, kept byte for byte, up to 64 KB of UTF-8."],
                    "title": ["type": "string", "maxLength": snippetTitleLimit, "description": "Optional short label, e.g. \"Uninstall command\"."],
                    "language": ["type": "string", "maxLength": 32, "description": "Optional syntax name for display only, e.g. bash, swift or json."],
                    "agent": ["type": "string", "description": "The conversation it appears in: puck, isabella, george or sky. Defaults to this session's agent."],
                ],
                required: ["text"],
                defaultsToSessionAgent: true,
                sessionAgent: sessionAgent,
                validate: checkSnippet,
                client: client
            ),
            AppTool(
                name: "keep_awake",
                description: "Turn Keep Awake on or off, as the session wheel toggle does. Idempotent: a request matching the current state changes nothing. Reports pending states (enabling, disabling, awaiting_approval when macOS asks to allow the power helper) instead of toggling twice.",
                properties: ["on": ["type": "boolean"]],
                required: ["on"],
                client: client
            ),
        ]
    }
}
