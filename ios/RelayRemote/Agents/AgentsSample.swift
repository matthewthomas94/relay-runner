#if DEBUG
import Foundation
import RelayRemoteKit
import RelayRemoteProtocol
import UIKit

/// Debug-only sample screens for the Agents tab, opened with
/// `--stage=app --agents-sample=<name>` for simulator screenshots. Each one is
/// a reference image's state: 21 ready, 22 holding, 23 playing, 24 not-running,
/// 25 unreachable, and long-draft for the dock at five lines. RR-617:
/// snippet and snippet-expanded show a snippet to copy, link-card a reply's link cards.
enum AgentsSample: String, CaseIterable {
    case ready, holding, playing
    case notRunning = "not-running"
    case unreachable
    case longDraft = "long-draft"
    case snippet
    case snippetExpanded = "snippet-expanded"
    case linkCard = "link-card"
    /// The `/` menu over a typed `/co`.
    case commandMenu = "command-menu"
    /// RR-644: the Mac chat's cards, one of each kind.
    case cardApproval = "card-approval"
    case cardQuestion = "card-question"
    case cardPicker = "card-picker"
    case cardPanel = "card-panel"
    /// Slash command menus as sheets: `/effort`, `/mcp`, a server in it, `/status`.
    case cardEffort = "card-effort"
    case cardMCP = "card-mcp"
    case cardMCPServer = "card-mcp-server"
    case cardStatus = "card-status"
    /// The Mac chat's work on the phone: a turn's tool calls, the working
    /// row, the to-do list, context and the 5-hour limit; `report` adds a
    /// command's output drawn as its parts.
    case work
    case report
    /// RR-668: rows of the Mac's chat: a command's output and messages from
    /// the Mac's chat, voice and terminal, a full reply in Markdown, and every
    /// kind of quiet row.
    case macRows = "mac-rows"
    case macReply = "mac-reply"
    case macStatus = "mac-status"

    @MainActor
    var state: AgentsScreenState {
        AgentsScreenState(agents: agents, voice: voice, talkMode: .hold)
    }

    @MainActor
    var agents: AgentsModel {
        let defaults = UserDefaults(suiteName: "relay-remote.samples") ?? .standard
        let agents = AgentsModel(store: ChatStore(directory: nil), defaults: defaults)
        agents.select(self == .notRunning ? "puck" : "george")
        let today = Calendar.current.startOfDay(for: .now)
        func at(_ hour: Int, _ minute: Int) -> Date { today.addingTimeInterval(Double(hour * 3600 + minute * 60)) }
        var george = [
            ChatMessage(role: .user, text: "Show each trail’s distance and climb on one line in the list.",
                        date: at(9, 31)),
            ChatMessage(role: .agent, text: "Done. Each row now shows distance and climb together, and long trail names wrap onto a second line.",
                        date: at(9, 33), seq: 11),
            ChatMessage(role: .status, text: "Created TJ-43 in trail-journal", date: at(9, 33), seq: 12),
            ChatMessage(role: .user, text: "Great. Run the tests once both are done.", date: at(9, 35)),
        ]
        if self == .ready || self == .playing {
            george.append(ChatMessage(role: .agent,
                                      text: "Both are merged and every test passes. I’ll start on the GPX export next.",
                                      date: at(9, 38), seq: 13))
        }
        if self == .snippet || self == .snippetExpanded {
            george = [
                ChatMessage(role: .user, text: "How do I remove the old build from my Mac?", date: at(9, 40)),
                ChatMessage(role: .agent, text: "I’ve sent you the command to copy.", date: at(9, 41), seq: 14),
                ChatMessage(role: .media, text: "Uninstall command", date: at(9, 41),
                            media: ChatMedia(Media(seq: 1, mediaId: Self.snippetID, agent: "george", kind: .snippet,
                                                   mime: "text/plain; charset=utf-8", filename: "snippet.txt",
                                                   byteSize: Self.snippetText.utf8.count, sha256: String(repeating: "0", count: 64),
                                                   caption: "Uninstall command", language: "bash"))),
            ]
        }
        if self == .linkCard {
            george = [
                ChatMessage(role: .user, text: "Where are the release notes?", date: at(9, 40)),
                ChatMessage(role: .agent, text: "They’re in the pull request: \(Self.pullRequest)", date: at(9, 41), seq: 14),
                ChatMessage(role: .agent, text: "The local preview at http://localhost:3000/trails stays a plain link.",
                            date: at(9, 42), seq: 15),
            ]
        }
        if self == .work {
            george.append(ChatMessage(role: .status, text: "", date: at(9, 36), tools: Self.sampleSteps,
                                      macRowId: "row-1"))
        }
        if self == .report {
            george = [
                ChatMessage(role: .user, text: "/context", date: at(9, 40)),
                ChatMessage(role: .media, text: "/context", date: at(9, 40),
                            media: ChatMedia(Media(seq: 2, mediaId: "sample-report", agent: "george", kind: .snippet,
                                                   mime: "text/plain; charset=utf-8", filename: "snippet.txt",
                                                   byteSize: 10, sha256: String(repeating: "0", count: 64),
                                                   caption: "/context", report: Self.sampleReport))),
            ]
        }
        if [.macRows, .macReply, .macStatus].contains(self) {
            for frame in macRowFrames(at(9, 40)) { agents.receive(.chatRow(frame)) }
            agents.fileQueuedRows()
            george = agents.chat("george")
        }
        agents.setSample(activities: ["puck": .off, "isabella": .off, "george": self == .work ? .working : .ready,
                                      "sky": .working],
                         marked: [], reachability: self == .unreachable ? .unreachable : .reachable,
                         chats: ["george": george], work: self == .work ? ["george": Self.sampleWork] : [:])
        return agents
    }

    var voice: VoiceSnapshot {
        var voice = VoiceSnapshot()
        switch self {
        case .ready: voice.waitingSeqs = [13]
        case .holding:
            voice.isTalking = true
            voice.transcript = "Could you add a dark mode preview to the trail card as well"
        case .playing: voice.playingSeq = 13
        case .notRunning, .unreachable, .longDraft, .snippet, .snippetExpanded, .linkCard, .commandMenu,
             .cardApproval, .cardQuestion, .cardPicker, .cardPanel, .cardEffort, .cardMCP, .cardMCPServer,
             .cardStatus, .work, .report, .macRows, .macReply, .macStatus: break
        }
        return voice
    }

    // MARK: RR-668 the Mac's rows

    private func macRowFrames(_ start: Date) -> [ChatRowFrame] {
        let rows: [(ChatRowKind, String)] = self == .macStatus ? [
            (.messagePhone, "Fix the trail list and run the tests"),
            (.progress, "Reading the trail list and its tests"),
            (.ticket, "Created TJ-43 in trail-journal"),
            (.worker, "TJ-43 worker started"),
            (.allowed, "Allowed · swift test --filter TrailListTests"),
            (.denied, "Denied · git push origin main"),
            (.answered, "Which suite first? · Trail list"),
            (.notice, "Couldn’t reach George’s session. The message was not sent."),
            (.compaction, "Compacted the conversation"),
            (.other, "A row from a later version of Relay Runner"),
        ] : self == .macReply ? [(.reply, Self.fullReply)] : [
            (.messageTerminal, "/model"),
            (.commandOutput, "```\nSet model to Fable 5.2 and saved as your default for new sessions\n```"),
            (.messageChat, "Which map tiles can we ship offline?"),
            (.reply, "OpenStreetMap’s own tiles can’t be bundled, but two hosts allow it."),
            (.messageVoice, "Compare the two that do"),
        ]
        return rows.enumerated().map { index, row in
            let id = { (index: Int) in String(format: "00000000-0000-0000-0000-%012d", index) }
            var chatRow = ChatRow(id: id(index), kind: row.0, date: start.addingTimeInterval(Double(index)).timeIntervalSince1970,
                                  text: row.1)
            if row.1 == Self.fullReply { chatRow.acknowledgement = "I’m comparing their terms and prices now." }
            return ChatRowFrame(agent: "george", rowId: id(index), after: index > 0 ? id(index - 1) : nil, row: chatRow)
        }
    }

    static let fullReply = """
    ## Offline tiles

    **Protomaps** fits best: one file, *no* per-tile fee.

    | Host | Offline use | Price | Limits |
    |---|---|---|---|
    | Protomaps | Yes, one `.pmtiles` file for a region you choose | Free | None |
    | MapTiler | Yes, on the paid plan | $25 a month | 500k tiles |

    > Both need the OpenStreetMap credit.

    - [x] Check the licence
    - [ ] Measure the file

    ```bash
    pmtiles extract world.pmtiles region.pmtiles --bbox=-0.5,51.2,0.3,51.7
    ```

    Terms: https://docs.protomaps.com
    """

    // MARK: Work

    static let sampleSteps = [
        WorkStep(id: "1", verb: "Read", target: "Sources/TrailList/TrailRow.swift", state: .done),
        WorkStep(id: "2", verb: "Edited", target: "Sources/TrailList/TrailRow.swift", state: .done,
                 diff: [ChatDiffLine(kind: .removed, text: "Text(trail.distance)"),
                        ChatDiffLine(kind: .added, text: "Text(\"\\(trail.distance) · \\(trail.climb)\")")],
                 added: 1, removed: 1),
        WorkStep(id: "3", verb: "Ran", target: "swift test --filter TrailListTests", state: .running),
    ]

    static var sampleWork: AgentWork {
        AgentWork(agent: "george", rowId: "row-1", steps: sampleSteps, working: true,
                  since: Date().addingTimeInterval(-72).timeIntervalSince1970, activity: "running a command",
                  todos: [WorkTodo(text: "Show distance and climb on one line", status: .completed),
                          WorkTodo(text: "Running the trail list tests", status: .inProgress),
                          WorkTodo(text: "Check the map and trip summary", status: .pending)],
                  contextTokens: 137_000, contextWindow: 500_000, fiveHourUsed: 42)
    }

    static let sampleReport = CommandReport(parts: [
        .meter(CommandReport.Meter(title: "Opus 5.5", value: "137k / 500k tokens", detail: "claude-opus-5-5",
                                   used: 27)),
        .table(title: "Estimated usage by category", header: ["Category", "Tokens", "Share"],
               rows: [["System prompt", "4.1k", "0.8%"], ["System tools", "18.2k", "3.6%"],
                      ["MCP tools", "41.7k", "8.3%"], ["Messages", "72.9k", "14.6%"],
                      ["Free space", "363k", "72.6%"]]),
        .list(title: "MCP tools", groups: [CommandReport.Group(items: ["relay-app", "relay-orchestrator"])]),
    ])

    // MARK: RR-617 snippet and link card

    static let snippetID = "6f1d2c3b-4a5e-4f60-8a7b-9c0d1e2f3a4b"
    static let pullRequest = "https://github.com/apple/swift/pull/1"

    /// A long uninstall command, about 2,000 characters, as an agent would send it.
    static let snippetText: String = {
        var lines = ["#!/bin/zsh", "# Remove Trail Journal and everything it left behind", "set -euo pipefail",
                     "osascript -e 'tell application \"Trail Journal\" to quit' 2>/dev/null || true"]
        for folder in ["Application Support", "Caches", "Preferences", "Logs", "Saved Application State",
                       "HTTPStorages", "WebKit", "Containers", "Group Containers", "LaunchAgents"] {
            lines.append("rm -rf \"$HOME/Library/\(folder)/com.example.trail-journal\"* \"$HOME/Library/\(folder)/TrailJournal\"*  # \(folder.lowercased())")
        }
        lines += ["defaults delete com.example.trail-journal 2>/dev/null || true",
                  "launchctl bootout gui/$(id -u)/com.example.trail-journal.helper 2>/dev/null || true",
                  "sudo rm -rf /Applications/Trail\\ Journal.app /Library/PrivilegedHelperTools/com.example.trail-journal.helper",
                  "sudo pkgutil --forget com.example.trail-journal 2>/dev/null || true",
                  "echo \"Trail Journal removed. Restart to clear its menu bar item.\""]
        return lines.joined(separator: "\n")
    }()

    var mediaSource: MediaSource {
        MediaSource(text: { $0 == Self.snippetID ? Self.snippetText : nil })
    }

    /// The pull request's card. Its picture is the one the Mac fetched, when
    /// the simulator's caches hold `rr617-sample-link.jpg`, else a drawn one.
    var linkPreviewSource: LinkPreviewSource {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        let picture = caches.appendingPathComponent("rr617-sample-link.jpg")
        if !FileManager.default.fileExists(atPath: picture.path) {
            let drawn = UIGraphicsImageRenderer(size: CGSize(width: 600, height: 300)).jpegData(withCompressionQuality: 0.8) { context in
                UIColor(red: 0.05, green: 0.06, blue: 0.08, alpha: 1).setFill()
                context.fill(CGRect(x: 0, y: 0, width: 600, height: 300))
                let title = NSAttributedString(string: "apple/swift · Pull request #1", attributes: [
                    .font: UIFont.systemFont(ofSize: 34, weight: .semibold), .foregroundColor: UIColor.white])
                title.draw(at: CGPoint(x: 40, y: 120))
            }
            try? drawn.write(to: picture)
        }
        let preview = CachedLinkPreview(url: Self.pullRequest, title: "Sample pull request title", siteName: "GitHub",
                                        imageFile: picture.lastPathComponent, imageWidth: 600, imageHeight: 300)
        return LinkPreviewSource(state: { url in
            if url == Self.pullRequest { return .ready(Self.samplePreview ?? preview) }
            return .plain
        }, imageURL: { _ in picture })
    }

    /// The title and site the Mac fetched, when the simulator's caches hold `rr617-sample-link.json`.
    private static var samplePreview: CachedLinkPreview? {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        guard let data = try? Data(contentsOf: caches.appendingPathComponent("rr617-sample-link.json")),
              let preview = try? JSONDecoder().decode(LinkPreview.self, from: data), let title = preview.title else { return nil }
        return CachedLinkPreview(url: pullRequest, title: title, siteName: preview.siteName, imageFile: "rr617-sample-link.jpg",
                                 imageWidth: preview.imageWidth, imageHeight: preview.imageHeight)
    }

    /// The Mac's list for the sample's `/` menu.
    var commandSource: CommandSource {
        CommandSource(commands: { _ in [
            CommandEntry(trigger: "/", name: "compact", detail: "Clear conversation history but keep a summary in context"),
            CommandEntry(trigger: "/", name: "config", detail: "Open config panel"),
            CommandEntry(trigger: "/", name: "context", detail: "Visualize current context usage as a colored grid"),
            CommandEntry(trigger: "/", name: "copy", detail: "Copy Claude's last response to clipboard"),
            CommandEntry(trigger: "/", name: "cost", detail: "Show the total cost and duration of the current session"),
            CommandEntry(trigger: "/", name: "code-review", detail: "Review the current diff for correctness bugs"),
        ] })
    }

    // MARK: RR-644 prompt cards

    /// The card the Mac's chat shows for George in each card sample.
    var promptCard: PromptCard? {
        switch self {
        case .cardApproval:
            return PromptCard(agent: "george", cardId: "sample", kind: .permission, title: "George wants to run a command",
                              subtitle: "Run the trail list tests", subject: "swift test --filter TrailListTests",
                              permission: "command",
                              field: PromptCardField(placeholder: "Or tell George what to do instead", action: "instead"),
                              actions: [PromptCardAction(id: "allow", title: "Allow", primary: true),
                                        PromptCardAction(id: "allow_session", title: "Don’t ask again for swift test"),
                                        PromptCardAction(id: "deny", title: "Deny")])
        case .cardQuestion:
            return PromptCard(agent: "george", cardId: "sample", kind: .question, title: "Tests",
                              message: "Which suite should I run first?",
                              rows: [PromptCardRow(label: "Trail list", note: "TrailListTests, the fastest", mark: "1"),
                                     PromptCardRow(label: "Map view", note: "Renders the map panel", mark: "2"),
                                     PromptCardRow(label: "GPX export", note: "GPXExportTests", mark: "3")],
                              highlighted: 0,
                              field: PromptCardField(label: "Something else", placeholder: "Type your own answer",
                                                     action: "other"),
                              actions: [PromptCardAction(id: "chat", title: "Chat about this instead"),
                                        PromptCardAction(id: "cancel", title: "Skip")])
        case .cardPicker:
            return PromptCard(agent: "george", cardId: "sample", kind: .picker, title: "Trust this folder?",
                              subtitle: "~/dev/trail-journal",
                              rows: [PromptCardRow(label: "Yes, I trust this folder"), PromptCardRow(label: "No, exit")],
                              highlighted: 0, actions: [PromptCardAction(id: "cancel", title: "Close")])
        case .cardPanel:
            let rows = [PromptCardRow(label: "Default (recommended)", detail: "Opus 5.5 for up to 50% of usage"),
                        PromptCardRow(label: "Opus 5.5", detail: "Most capable", current: true),
                        PromptCardRow(label: "Fable 5.2", detail: "Long tasks"),
                        PromptCardRow(label: "Sonnet 5.5", detail: "Everyday tasks"),
                        PromptCardRow(label: "Haiku 5.5", detail: "Fastest")]
            return PromptCard(agent: "george", cardId: "sample", kind: .panel, title: "Select model",
                              subtitle: "Switch between Claude models. Applies to this session and future sessions.",
                              rows: rows, highlighted: 1,
                              blocks: rows.indices.map { PromptCardBlock(type: "row", index: $0) } + [
                                PromptCardBlock(type: "rule"),
                                PromptCardBlock(type: "control", text: "◐ Medium effort (default)",
                                                actions: [PromptCardAction(id: "control.0.0", title: "←"),
                                                          PromptCardAction(id: "control.0.1", title: "→")]),
                              ],
                              actions: [PromptCardAction(id: "key.0", title: "Use this session only"),
                                        PromptCardAction(id: "key.1", title: "Save", primary: true),
                                        PromptCardAction(id: "key.2", title: "Cancel", role: "dismiss")])
        case .cardEffort:
            return PromptCard(agent: "george", cardId: "sample", kind: .panel, title: "Effort",
                              subtitle: "How hard Opus 5.5 thinks before it answers.",
                              rows: [], chooser: PromptCardChooser(options: ["low", "medium", "high", "xhigh", "max"],
                                                                   selected: 1, captions: ["Faster", "Smarter"]),
                              blocks: [PromptCardBlock(type: "chooser"),
                                       PromptCardBlock(type: "text", text: "Ultracode is off", muted: true)],
                              actions: [PromptCardAction(id: "key.0", title: "This session only"),
                                        PromptCardAction(id: "key.1", title: "Save", primary: true),
                                        PromptCardAction(id: "key.2", title: "Cancel", role: "dismiss")])
        case .cardMCP:
            let rows = [PromptCardRow(label: "relay-orchestrator", detail: "24 tools", mark: "✔"),
                        PromptCardRow(label: "relay-app", detail: "18 tools", mark: "✔"),
                        PromptCardRow(label: "kicad", detail: "Off", mark: "◯"),
                        PromptCardRow(label: "Gmail", detail: "Needs sign-in", mark: "⚠"),
                        PromptCardRow(label: "Google Calendar", detail: "9 tools", mark: "✔"),
                        PromptCardRow(label: "figma-remote", detail: "41 tools", mark: "✔"),
                        PromptCardRow(label: "swift-lsp", detail: "Failed", mark: "✘")]
            return PromptCard(agent: "george", cardId: "sample", kind: .panel, title: "Manage MCP servers",
                              subtitle: "7 servers", rows: rows, highlighted: 0,
                              blocks: [PromptCardBlock(type: "heading", text: "User MCPs")]
                                + (0...2).map { PromptCardBlock(type: "row", index: $0) }
                                + [PromptCardBlock(type: "heading", text: "claude.ai")]
                                + (3...4).map { PromptCardBlock(type: "row", index: $0) }
                                + [PromptCardBlock(type: "heading", text: "Plugin MCPs")]
                                + (5...6).map { PromptCardBlock(type: "row", index: $0) },
                              actions: [PromptCardAction(id: "key.0", title: "Esc", role: "dismiss")])
        case .cardMCPServer:
            return PromptCard(agent: "george", cardId: "sample", kind: .panel, title: "relay-orchestrator",
                              subtitle: "User MCP",
                              rows: [PromptCardRow(label: "View tools", detail: "24"), PromptCardRow(label: "Reconnect"),
                                     PromptCardRow(label: "Disable in this project"), PromptCardRow(label: "Back")],
                              highlighted: 0,
                              blocks: [PromptCardBlock(type: "text", text: "Status:   ✔ connected"),
                                       PromptCardBlock(type: "text", text: "Command:   relay-orchestrator-mcp"),
                                       PromptCardBlock(type: "text", text: "Config:   ~/.claude.json"),
                                       PromptCardBlock(type: "text", text: "Capabilities:   tools · resources"),
                                       PromptCardBlock(type: "rule")]
                                + (0...3).map { PromptCardBlock(type: "row", index: $0) },
                              actions: [PromptCardAction(id: "key.0", title: "Back", role: "dismiss")])
        case .cardStatus:
            return PromptCard(agent: "george", cardId: "sample", kind: .panel, title: "Status",
                              tabs: [PromptCardTab(title: "Status"), PromptCardTab(title: "Config"),
                                     PromptCardTab(title: "Usage"), PromptCardTab(title: "Stats")],
                              activeTab: 0, tabsSelectable: true, rows: [],
                              blocks: [PromptCardBlock(type: "text", text: "Version:   2.1.353"),
                                       PromptCardBlock(type: "text", text: "Session:   trail-journal"),
                                       PromptCardBlock(type: "text", text: "Model:   Opus 5.5"),
                                       PromptCardBlock(type: "text", text: "cwd:   ~/dev/trail-journal"),
                                       PromptCardBlock(type: "text", text: "Login:   Claude Max"),
                                       PromptCardBlock(type: "heading", text: "System diagnostics"),
                                       PromptCardBlock(type: "text", text: "⚠ 2 MCP servers need attention", muted: true)],
                              actions: [PromptCardAction(id: "key.0", title: "Esc", role: "dismiss")])
        default:
            return nil
        }
    }

    var promptCardSource: PromptCardSource {
        let card = promptCard
        return PromptCardSource(card: { slug in card.flatMap { $0.agent == slug ? PromptCardModel(card: $0) : nil } })
    }

    var draft: String {
        if self == .commandMenu { return "/co" }
        guard self == .longDraft else { return "" }
        return "Could you add a dark mode preview to the trail card as well, then check that the list, the map and the trip summary all line up with the designs before you run the tests again"
    }
}

import SwiftUI

/// `--agents-sample=play-demo`: presses Play on its own every few seconds,
/// so the dock's Play and Replay swap can be recorded in the simulator. The
/// voice beam follows the live voice layer, not this demo; add
/// `--sample-glow=cycle` to see it.
struct AgentsPlayDemo: View {
    @State private var playing = false
    /// One model for both states, so the messages keep their identities.
    @State private var agents = AgentsSample.ready.agents

    var body: some View {
        AgentsScreen(state: AgentsScreenState(agents: agents,
                                              voice: (playing ? AgentsSample.playing : .ready).voice,
                                              talkMode: .hold))
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1.5))
                playing = true
                try? await Task.sleep(for: .seconds(2.5))
                playing = false
            }
        }
    }
}
#endif
